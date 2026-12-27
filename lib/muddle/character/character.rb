# Anyone who can be in a location: players and non-player characters.
class Character
  attr_reader :name, :max_hitpoints
  attr_accessor :location, :hitpoints
  # Who this character is fighting, or nil. Together with the times below it's
  # managed by the engine (see Combat).
  attr_accessor :target, :next_blow_at, :next_heal_at

  def initialize(name, location, max_hitpoints)
    @name = name
    @location = location
    @max_hitpoints = @hitpoints = max_hitpoints
  end

  # What this character's weapon adds to every blow.
  def damage
    0
  end

  # What this character's armor takes off every blow.
  def protection
    0
  end

  # Only players have somebody to tell things to.
  def deliver(_event)
  end

  def to_s
    @name
  end
end
