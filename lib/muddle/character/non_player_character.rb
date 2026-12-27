require_relative "character"

class NonPlayerCharacter < Character
  attr_reader :id, :description, :damage, :home, :respawn
  # What this character may leave behind when defeated: item => chance.
  attr_reader :drops
  # What this character tells people who talk to it, one line at a time.
  attr_reader :says
  # What happens when somebody gives it an item: item id => Effect.
  attr_reader :wants
  # When this character next wanders off, or returns after a defeat; managed by
  # the engine.
  attr_accessor :next_move_at, :returns_at
  # When this character attacks somebody it has seen, or goes after somebody
  # who ran away; managed by the engine.
  attr_accessor :attacks_at, :chases_at

  # A defeated character returns to its home after respawn seconds. It roams
  # everywhere (true), nowhere (false) or in a list of locations, by id.
  def initialize(id, name, description, hitpoints, location, damage: 0, respawn: 120, drops: {}, roams: true, says: [], wants: {}, aggressive: false, follows: false)
    super(name, location, hitpoints)
    @id = id
    @description = description
    @damage = damage
    @home = location
    @respawn = respawn
    @drops = drops
    @roams = roams
    @says = says
    @wants = wants
    @aggressive = aggressive
    @follows = follows
  end

  # Aggressive characters attack players on sight.
  def aggressive?
    @aggressive
  end

  # Whether this character goes after players who run away from a fight.
  def follows?
    @follows
  end

  def goes_to?(location)
    location.equal?(@home) || @roams == true || (@roams && @roams.include?(location.id))
  end
end
