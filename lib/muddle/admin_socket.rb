require "json"
require "socket"

# Lets somebody with access to the machine manage the running game, by sending
# a line of JSON to a socket in the file system. Only the user that runs the
# server can open it. See bin/muddle-admin.
class AdminSocket
  MAX_LINE_BYTES = 1024

  # Sends a request to a running server and returns its answer.
  def self.request(path, message)
    UNIXSocket.open(path) do |socket|
      socket.puts(JSON.generate(message))
      JSON.parse(socket.gets || raise(EOFError, "the server didn't answer"))
    end
  end

  # The block gets every request, as a hash, and returns the answer.
  def initialize(path, &handler)
    @path = path
    @handler = handler
  end

  def run(task)
    remove # left behind by a crash
    previous = File.umask(0o177)
    server = begin
        UNIXServer.new(@path)
      ensure
        File.umask(previous)
      end
    loop do
      socket = server.accept
      task.async { answer(socket) }
    end
  ensure
    server&.close
    remove
  end

  private

  def answer(socket)
    request = JSON.parse(socket.gets("\n", MAX_LINE_BYTES).to_s)
    socket.puts(JSON.generate(@handler.call(request)))
  rescue JSON::ParserError, SystemCallError, IOError
    # Their problem.
  ensure
    socket.close
  end

  def remove
    File.delete(@path) if File.socket?(@path)
  end
end
