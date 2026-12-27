require_relative "character"

class NonPlayerCharacter < Character
  attr_reader :id, :description, :damage, :home, :respawn
  # What this character may leave behind when defeated: item => chance.
  attr_reader :drops
  # What this character tells people who talk to it, one line at a time.
  attr_reader :says
  # When this character next wanders off, or returns after a defeat; managed by
  # the engine.
  attr_accessor :next_move_at, :returns_at

  # A defeated character returns to its home after respawn seconds. It roams
  # everywhere (true), nowhere (false) or in a list of locations, by id.
  def initialize(id, name, description, hitpoints, location, damage: 0, respawn: 120, drops: {}, roams: true, says: [])
    super(name, location, hitpoints)
    @id = id
    @description = description
    @damage = damage
    @home = location
    @respawn = respawn
    @drops = drops
    @roams = roams
    @says = says
  end

  def goes_to?(location)
    location.equal?(@home) || @roams == true || (@roams && @roams.include?(location.id))
  end
end
