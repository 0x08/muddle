# One browser connection, as seen by the engine. Events are queued here and
# written to the socket by the connection's own task, so the engine never has
# to wait for a slow browser.
class Client
  MAX_QUEUED = 200

  # Where the browser is: an IP address, or nil if unknown.
  attr_reader :address

  def initialize(address = nil)
    @address = address
    @outbox = Thread::Queue.new
  end

  def deliver(event)
    return if @outbox.closed?
    # A client this far behind isn't reading any more.
    return close if @outbox.size >= MAX_QUEUED
    @outbox.push(event)
  end

  # Events that are already queued are still sent.
  def close
    @outbox.close
  end

  def closed?
    @outbox.closed?
  end

  # Waits for the next event; nil once closed and empty.
  def next_event
    @outbox.pop
  end
end
