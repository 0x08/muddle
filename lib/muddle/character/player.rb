require_relative "character"

# A character played by somebody with an account.
class Player < Character
  attr_reader :id, :inventory
  attr_writer :name
  # The connected client, or nil while the player is disconnected.
  attr_accessor :client, :disconnected_at

  def initialize(id, name, location)
    super(name, location)
    @id = id
    @inventory = []
  end

  def description
    "#{name} is a fellow adventurer."
  end

  def deliver(event)
    @client&.deliver(event)
  end
end
