require_relative "character"
require_relative "../item/weapon"

# A character played by somebody with an account.
class Player < Character
  HITPOINTS = 20

  attr_reader :id, :inventory
  attr_writer :name
  # The connected client, or nil while the player is disconnected.
  attr_accessor :client, :disconnected_at

  def initialize(id, name, location)
    super(name, location, HITPOINTS)
    @id = id
    @inventory = []
  end

  def description
    "#{name} is a fellow adventurer."
  end

  # Players fight with the best weapon they carry.
  def damage
    @inventory.grep(Weapon).map(&:damage).max || 0
  end

  def deliver(event)
    @client&.deliver(event)
  end
end
