require_relative "character"
require_relative "../item/armor"
require_relative "../item/weapon"

# A character played by somebody with an account.
class Player < Character
  HITPOINTS = 20

  attr_reader :id, :inventory
  # The engine of the world this player is in.
  attr_accessor :world
  attr_writer :name
  # The connected client, or nil while the player is disconnected.
  attr_accessor :client, :disconnected_at
  # Whether this character has yet to enter the world for the first time.
  attr_accessor :newcomer
  # How many times this player has heard each list of lines of an NPC.
  attr_reader :heard
  # The id of the location this player was in before.
  attr_accessor :came_from
  # Keys of the notes in the journal, and of the things this player has given
  # and used, see Effect.
  attr_reader :notes, :done
  # How the player is known, or nil.
  attr_accessor :title
  # For how many seconds somebody has played this character.
  attr_accessor :played

  def initialize(id, name, location)
    super(name, location, HITPOINTS)
    @id = id
    @inventory = []
    @newcomer = false
    @heard = Hash.new(0)
    @notes = []
    @done = []
    @played = 0
  end

  def description
    title ? "This is #{name}, #{title}." : "#{name} is a fellow adventurer."
  end

  # Whether this player has done something, by its key, or carries an item, by
  # "item/<id>".
  def meets?(key)
    return @done.include?(key) unless key.start_with?("item/")
    @inventory.any? { |item| "item/#{item.id}" == key }
  end

  # Players use the best weapon and armor they carry.
  def weapon
    @inventory.grep(Weapon).max_by(&:damage)
  end

  def armor
    @inventory.grep(Armor).max_by(&:protection)
  end

  def damage
    weapon&.damage || 0
  end

  def protection
    armor&.protection || 0
  end

  def deliver(event)
    @client&.deliver(event)
  end
end
