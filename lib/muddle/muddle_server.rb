require "async"
require "async/http/endpoint"
require "async/http/protocol/http11"
require "async/http/server"
require "async/websocket/adapters/http"
require "ipaddr"
require "json"
require "logger"
require "protocol/http/response"
require_relative "admin_socket"
require_relative "client"

# Serves the web page and connects browsers to the engine over WebSockets.
#
# Everything runs in one thread. Connections only put messages in the inbox;
# the game loop takes them out one by one and is the only code that touches the
# lobby and the engine, so those need no locks.
class MuddleServer
  TICK_SECONDS = 0.5
  # How long the last messages get to go out when stopping.
  GRACE_SECONDS = 1
  # At most 10 messages per second from each connection; more has to wait.
  MESSAGE_INTERVAL = 0.1
  MAX_FRAME_BYTES = 4096
  STALLED_SECONDS = 10
  SAVE_SECONDS = 10
  # Passwords waiting to be processed, at about 0.4 seconds each.
  MAX_JOBS = 20

  PUBLIC_DIRECTORY = File.expand_path("../../public", __dir__)
  FILES = {
    "/" => ["index.html", "text/html; charset=utf-8"],
    "/style.css" => ["style.css", "text/css; charset=utf-8"],
    "/client.js" => ["client.js", "text/javascript; charset=utf-8"],
  }.freeze
  HEADERS = {
    "cache-control" => "no-cache",
    "content-security-policy" => "default-src 'none'; img-src data:; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    "x-content-type-options" => "nosniff",
    "referrer-policy" => "no-referrer",
  }.freeze

  # The library accepts frames of any size, so set a limit.
  module FrameLimit
    def read_frame(maximum_frame_size = MAX_FRAME_BYTES)
      super
    end
  end

  class Connection < Async::WebSocket::Connection
    attr_reader :last_seen

    def initialize(framer, ...)
      super(framer.extend(FrameLimit), ...)
      @last_seen = MuddleServer.now
    end

    def read_frame
      super.tap { @last_seen = MuddleServer.now }
    end

    # Our own client never splits its messages over several frames.
    def receive_continuation(_frame)
      raise Protocol::WebSocket::ProtocolError, "Fragmented messages are not supported!"
    end
  end

  def self.now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # Behind a proxy, addresses come from the X-Forwarded-For header. Anybody can
  # send that, so it's ignored otherwise.
  def initialize(lobby, host: "0.0.0.0", port: 8080, silence_seconds: 60, state_file: nil, admin_path: nil, behind_proxy: false, logger: Logger.new($stdout))
    @lobby = lobby
    @lobby.background = method(:in_background)
    # Browsers answer pings by themselves, so a silent connection is a dead one.
    @silence_seconds = silence_seconds
    @state_file = state_file
    @admin_path = admin_path
    @behind_proxy = behind_proxy
    @url = "http://#{host}:#{port}"
    @logger = logger
    @inbox = Thread::Queue.new
    @jobs = Thread::Queue.new
    @last_tick = nil
    @statistics = "{}"
    @sessions = {}.compare_by_identity # client => queue that ends its session
    @files = FILES.transform_values do |file, type|
      [File.binread(File.join(PUBLIC_DIRECTORY, file)), type]
    end
  end

  # Runs until SIGTERM or SIGINT.
  def run
    signals = Thread::Queue.new
    %w[TERM INT].each { |signal| trap(signal) { signals.push(signal) } }
    Sync do |task|
      start(task)
      @logger.info("received SIG#{signals.pop}, stopping")
      stop
    end
  end

  # Starts the game loop and the web server in the background.
  def start(parent)
    if (state = @state_file&.load)
      @lobby.restore(state, self.class.now)
    end
    endpoint = Async::HTTP::Endpoint.parse(@url, protocol: Async::HTTP::Protocol::HTTP11)
    bound = endpoint.bound
    @last_tick = self.class.now
    @serving = parent.async do |task|
      task.async { run_game_loop }
      task.async { run_jobs }
      task.async { loop { @inbox.push([:tick]); sleep(TICK_SECONDS) } }
      task.async { loop { sleep(SAVE_SECONDS); @inbox.push([:save]) } } if @state_file
      task.async { |t| AdminSocket.new(@admin_path) { |request| administer(request) }.run(t) } if @admin_path
      Async::HTTP::Server.new(method(:call), bound, protocol: endpoint.protocol, scheme: endpoint.scheme).run
      @logger.info("listening on #{@url}")
      task.children.each(&:wait)
    ensure
      task.children.to_a.each(&:stop)
      bound.close
    end
  end

  def stop
    @inbox.push([:shutdown])
    sleep(GRACE_SECONDS)
    # Async doesn't stop a connection that is still busy, so end those first.
    @sessions.each_value { |finished| finished.push(true) }
    @serving.stop
  end

  def call(request)
    path = request.path.split("?", 2).first
    if path == "/ws"
      Async::WebSocket::Adapters::HTTP.open(request, handler: Connection, extensions: nil) { |c| serve(c, address_of(request)) } ||
        respond(426, "WebSocket connections only\n")
    elsif !%w[GET HEAD].include?(request.method)
      respond(405, "Method not allowed\n")
    elsif path == "/healthz"
      healthy? ? respond(200, "ok\n") : respond(503, "game loop stalled\n")
    elsif path == "/statistics"
      respond(200, @statistics, "application/json")
    elsif (content, type = @files[path])
      respond(200, content, type)
    else
      respond(404, "Not found\n")
    end
  end

  private

  def respond(status, body, type = "text/plain; charset=utf-8")
    Protocol::HTTP::Response[status, HEADERS.merge("content-type" => type), [body]]
  end

  # IPv6 users have a whole /64 network to themselves, so that counts as one.
  def address_of(request)
    forwarded = Array(request.headers["x-forwarded-for"]).last if @behind_proxy
    address = IPAddr.new(forwarded || request.remote_address.ip_address.split("%").first).native
    (address.ipv6? ? address.mask(64) : address).to_s
  rescue IPAddr::Error, SocketError
    nil
  end

  # Waits for the game loop to deal with a request from the administrator.
  def administer(request)
    return { error: "Unknown request." } unless request.is_a?(Hash) && request["action"] == "reset-password"
    answer = Thread::Queue.new
    @inbox.push([:reset_password, request["account"], answer])
    account, result = answer.pop
    account ? { account: account, password: result } : { error: result }
  end

  def healthy?
    self.class.now - @last_tick < STALLED_SECONDS
  end

  def run_game_loop
    while (action, *arguments = @inbox.pop)
      begin
        now = self.class.now
        case action
        when :receive then @lobby.receive(*arguments, now)
        when :disconnect then @lobby.disconnect(*arguments, now)
        when :reset_password
          name, answer = arguments
          @lobby.reset_password(name, now) { |*result| answer.push(result) }
        when :job_done
          done, result = arguments
          done.call(result)
        when :shutdown
          @lobby.shutdown
          @sessions.each_key(&:close) # those who hadn't joined yet
          save
        when :save then save
        when :tick
          @lobby.tick(now)
          @last_tick = now
          @statistics = JSON.generate(@lobby.statistics)
        end
        save if @lobby.accounts_changed?
      rescue => e
        # One broken command shouldn't end the game for everybody.
        @logger.error("#{action} failed: #{e.full_message(highlight: false)}")
      end
    end
  end

  # Does slow work without holding up the game loop, which gets the result.
  def in_background(work, &done)
    if @jobs.size >= MAX_JOBS
      @inbox.push([:job_done, done, nil])
    else
      @jobs.push([work, done])
    end
  end

  # One at a time, so passwords never take more than one processor or 32 MB.
  def run_jobs
    while (work, done = @jobs.pop)
      result = begin
          Thread.new { work.call }.tap { |t| t.report_on_exception = false }.value
        rescue => e
          @logger.error("background job failed: #{e.class}")
          nil
        end
      @inbox.push([:job_done, done, result])
    end
  end

  def save
    @state_file&.save(@lobby.state)
  end

  # Handles one browser. The session is over as soon as reading, writing or
  # pinging ends.
  def serve(connection, address)
    client = Client.new(address)
    finished = @sessions[client] = Thread::Queue.new
    tasks = [
      -> { read_messages(connection, client) },
      -> { write_events(connection, client) },
      -> { ping(connection) },
    ].map do |work|
      Async do
        work.call
      rescue Protocol::WebSocket::Error, IOError, SystemCallError
        # The browser went away or misbehaved; either way we're done with it.
      ensure
        finished.push(true)
      end
    end
    finished.pop
  ensure
    @sessions.delete(client)
    client.close
    @inbox.push([:disconnect, client])
    tasks&.each(&:stop)
  end

  def read_messages(connection, client)
    while (message = connection.read)
      data = parse(message.buffer) or return
      @inbox.push([:receive, client, data])
      sleep(MESSAGE_INTERVAL)
    end
  end

  def parse(text)
    data = JSON.parse(text)
    data if data.is_a?(Hash)
  rescue JSON::ParserError, EncodingError
    nil
  end

  def write_events(connection, client)
    while (event = client.next_event)
      connection.send_text(JSON.generate(event))
      connection.flush
    end
    connection.close!
  end

  def ping(connection)
    while self.class.now - connection.last_seen < @silence_seconds
      sleep(@silence_seconds / 3.0)
      connection.send_ping
      connection.flush
    end
  end
end
