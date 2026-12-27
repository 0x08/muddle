require "minitest/autorun"
require "async/http/client"
require "async/websocket/client"
require "socket"
require "tmpdir"
require "yaml"
require_relative "../lib/muddle"

# Runs the real server on a free local port.
class MuddleServerTest < Minitest::Test
  def with_server(**options)
    port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
    logger = Logger.new(nil)
    configuration = Configuration.new(logger: logger)
    configuration.parse(File.expand_path("../config/example.yaml", __dir__))
    engine = MuddleEngine.new(configuration, logger: logger)
    server = MuddleServer.new(Lobby.new(engine, logger: logger), host: "127.0.0.1", port: port, logger: logger, **options)
    Sync do |task|
      server.start(task)
      task.with_timeout(10) { yield port, server }
    ensure
      # Also proves that stopping doesn't wait for open connections.
      task.with_timeout(3) { server.stop }
    end
  end

  def play(port, **options)
    endpoint = Async::HTTP::Endpoint.parse("http://127.0.0.1:#{port}/ws")
    Async::WebSocket::Client.connect(endpoint, **options) { |connection| yield connection }
  end

  def transmit(connection, message)
    connection.send_text(JSON.generate(message))
    connection.flush
  end

  def join(connection, name)
    transmit(connection, type: "register", account: name, password: "password of #{name}")
    receive_until(connection) { |e| e["type"] == "menu" }
    transmit(connection, type: "create", name: name)
    receive_until(connection) { |e| e["type"] == "menu" }
    transmit(connection, type: "play", name: name)
    receive_until(connection) { |e| e["type"] == "room" }
  end

  def receive_until(connection)
    while (message = connection.read)
      event = JSON.parse(message.buffer)
      return event if yield event
    end
    flunk "connection closed"
  end

  def test_two_players_talk
    with_server do |port|
      play(port) do |anna|
        join(anna, "Anna")
        play(port) do |bob|
          join(bob, "Bob")
          transmit(bob, type: "command", text: "say ahoy")
          assert receive_until(anna) { |e| e["text"] == "Bob says: ahoy" }
        end
      end
    end
  end

  def test_pages
    with_server do |port|
      client = Async::HTTP::Client.new(Async::HTTP::Endpoint.parse("http://127.0.0.1:#{port}"))
      { "/" => 200, "/client.js" => 200, "/favicon.svg" => 200, "/icon.png" => 200, "/style.css?x=1" => 200, "/healthz" => 200, "/statistics" => 200, "/ws" => 426,
        "/../Gemfile" => 404, "/nope" => 404 }.each do |path, status|
        response = client.get(path)
        assert_equal status, response.status, path
        response.finish
      end
      client.close
    end
  end

  def test_bad_messages_only_end_their_own_connection
    with_server do |port|
      ["not json", "[1]", "x" * 5000].each do |bad|
        play(port) do |connection|
          connection.send_text(bad)
          connection.flush
          assert_nil connection.read
        rescue Protocol::WebSocket::Error, EOFError, SystemCallError
          # Also a fine way to be thrown out.
        end
      end
      play(port) do |anna|
        assert join(anna, "Anna")
      end
    end
  end

  # Opens a WebSocket by hand, to see exactly what the server sends.
  def raw_websocket(port)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write("GET /ws HTTP/1.1\r\nHost: test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
                 "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
    nil until socket.gets == "\r\n"
    socket
  end

  def test_silent_connections_are_dropped
    with_server(silence_seconds: 0.6) do |port|
      play(port) do |anna|
        join(anna, "Anna")
        answering = Async { receive_until(anna) { |e| e["text"] == "never" } }
        socket = raw_websocket(port)
        pings, close = socket.read.b.split("\x88".b, 2)
        assert_operator pings.scan("\x89\x00".b).size, :>=, 2
        refute_nil close, "no close frame"
        sleep 1
        assert answering.running?, "a connection that answers pings was dropped"
        answering.stop
      end
    end
  end

  def test_stop_ends_connections_that_never_joined
    with_server do |port, server|
      socket = raw_websocket(port)
      server.stop
      assert_equal "\x88\x02\x03\xE8".b, socket.read.b, "expected exactly one close frame"
    end
  end

  # Browsers that leave while their password is being processed mustn't stay
  # behind as connected.
  def test_leaving_during_registration
    with_server do |port|
      play(port) { |c| transmit(c, type: "register", account: "Anna", password: "password of Anna") }
      play(port) do |connection|
        transmit(connection, type: "register", account: "Bob", password: "password of Bob")
        receive_until(connection) { |e| e["type"] == "menu" }
        transmit(connection, type: "logout")
        assert receive_until(connection) { |e| e["type"] == "closed" }
      end
    end
  end

  def address_seen_by_lobby(forwarded, **options)
    seen = nil
    with_server(**options) do |port, server|
      server.instance_variable_get(:@lobby).define_singleton_method(:receive) { |client, *| seen = client.address; client.close }
      play(port, headers: [["x-forwarded-for", forwarded]]) do |connection|
        transmit(connection, type: "hello")
        connection.read
      end
    end
    seen
  end

  def test_addresses
    assert_equal "127.0.0.1", address_seen_by_lobby("5.6.7.8")
    assert_equal "5.6.7.8", address_seen_by_lobby("1.2.3.4, 5.6.7.8", behind_proxy: true)
    assert_equal "2001:db8:1:2::", address_seen_by_lobby("2001:db8:1:2:3:4:5:6", behind_proxy: true)
    assert_nil address_seen_by_lobby("nonsense", behind_proxy: true)
  end

  def test_admin_resets_a_password
    Dir.mktmpdir do |directory|
      path = File.join(directory, "state.yaml")
      UNIXServer.new("#{path}.sock").close # as after a crash
      with_server(admin_path: "#{path}.sock", state_file: StateFile.new(path)) do |port|
        play(port) { |connection| join(connection, "Anna") }
        assert_equal 0o600, File.stat("#{path}.sock").mode & 0o777
        admin = File.expand_path("../bin/muddle-admin", __dir__)
        output = IO.popen({ "MUDDLE_STATE" => path }, [RbConfig.ruby, admin, "reset-password", "anna"], &:read)
        password = output[/password of Anna is: (\w+)/, 1]
        refute_nil password, output
        play(port) do |connection|
          transmit(connection, type: "login", account: "Anna", password: password)
          assert receive_until(connection) { |e| e["type"] == "menu" }
        end
        refute_includes File.read(path), password
        assert_equal "There is no account with that name.", AdminSocket.request("#{path}.sock", action: "block", argument: "x")["error"]
        assert_equal "Unknown action.", AdminSocket.request("#{path}.sock", action: "explode")["error"]
        assert_raises(EOFError) { AdminSocket.request("#{path}.sock", "x" * 2000) }
      end
      refute File.exist?("#{path}.sock")
    end
  end
end
