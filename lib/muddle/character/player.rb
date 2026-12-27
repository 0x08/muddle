require_relative "character"

class Player < Character
  attr_reader :token, :inventory
  # The connected client, or nil while the player is disconnected.
  attr_accessor :client, :disconnected_at

  def initialize(name, location, token, client)
    super(name, location)
    @token = token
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
