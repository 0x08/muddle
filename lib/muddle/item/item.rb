class Item
  attr_reader :id, :name, :description
  # Tells apart items of the same kind, e.g. "beach/rusty_sword/1" for the first
  # sword that the configuration puts on the beach. Used to save the world.
  attr_accessor :key
  # Whether this is one of possibly many: taken from a place where new ones
  # appear, or dropped by an NPC. Copies disappear when left lying around.
  attr_accessor :copy
  # After how many seconds a new one appears when this one is taken; nil if it
  # is unique.
  attr_accessor :respawn
  # The id of the location where the configuration puts it, if any.
  attr_accessor :home
  # What this treasure adds to the score; 0 if it isn't one.
  attr_accessor :value
  # How many of these somebody can carry; nil if there's no limit.
  attr_accessor :limit
  # When this one disappears; managed by the engine.
  attr_accessor :expires_at

  def initialize(id, name, description)
    @id = id
    @name = name
    @description = description
    @value = 0
  end

  # What it does, for people who take a closer look.
  def details
    nil
  end

  def to_s
    @name
  end
end
