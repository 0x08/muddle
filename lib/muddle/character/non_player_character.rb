require_relative "character"

class NonPlayerCharacter < Character
  attr_reader :id, :description, :damage, :home, :respawn
  # When this character next wanders off, or returns after a defeat; managed by
  # the engine.
  attr_accessor :next_move_at, :returns_at

  # A defeated character returns to its home after respawn seconds.
  def initialize(id, name, description, hitpoints, location, damage: 0, respawn: 120)
    super(name, location, hitpoints)
    @id = id
    @description = description
    @damage = damage
    @home = location
    @respawn = respawn
  end
end
