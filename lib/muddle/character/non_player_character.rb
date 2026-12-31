require_relative "../reactive"
require_relative "character"

class NonPlayerCharacter < Character
  include Reactive

  attr_reader :id, :description, :damage, :home, :respawn
  # What this character may leave behind when defeated: item => chance.
  attr_reader :drops
  # What this character tells people who talk to it, one line at a time.
  attr_reader :says
  # What it says instead to people who have done something: key of what they
  # did => lines. The last one that applies counts.
  attr_reader :says_after
  # Keys of what makes this character leave a player alone, see Player#meets?
  attr_reader :aggressive_unless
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
  def initialize(id, name, description, hitpoints, location, damage: 0, respawn: 120, drops: {}, roams: true, says: [], says_after: {}, description_after: {}, wants: {}, aggressive: false, aggressive_unless: [], follows: false)
    super(name, location, hitpoints)
    @id = id
    @description = description
    @damage = damage
    @home = location
    @respawn = respawn
    @drops = drops
    @roams = roams
    @says = says
    @says_after = says_after
    @description_after = description_after
    @wants = wants
    @aggressive = aggressive
    @aggressive_unless = aggressive_unless
    @follows = follows
  end

  def lines_for(player)
    after(@says_after, player) || @says
  end

  # Aggressive characters attack players on sight.
  def aggressive?
    @aggressive
  end

  def leaves_alone?(player)
    @aggressive_unless.any? { |key| player.meets?(key) }
  end

  # Whether this character goes after players who run away from a fight.
  def follows?
    @follows
  end

  def goes_to?(location)
    location.equal?(@home) || @roams == true || (@roams && @roams.include?(location.id))
  end
end
