require_relative "character"

class Player < Character
  attr_reader :id, :inventory
  # The connected client, or nil while the player is disconnected.
  attr_accessor :client, :disconnected_at

  def initialize(name, location, id, client = nil)
    super(name, location)
    @id = id
    @client = client
    @inventory = []
  end

  def description
    "#{name} is a fellow adventurer."
  end

  def deliver(event)
    @client&.deliver(event)
  end
end
