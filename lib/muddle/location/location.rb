require_relative "../reactive"

class Location
  include Reactive

  DIRECTIONS = {
    "n" => "north", "e" => "east", "s" => "south", "w" => "west",
    "ne" => "northeast", "se" => "southeast", "sw" => "southwest", "nw" => "northwest",
    "u" => "up", "d" => "down",
  }.freeze
  OPPOSITES = %w[n s e w ne sw nw se u d].each_slice(2).flat_map { |a, b| [[a, b], [b, a]] }.to_h.freeze

  # A way out: the id of the location it leads to, one of the DIRECTIONS above
  # or nil, and the ids of the items that open it or nil if it's always open.
  Exit = Struct.new(:destination, :direction, :keys)

  # Turns "n" or "north" into "n"; nil if it isn't a direction.
  def self.direction(text)
    text = text.downcase
    DIRECTIONS.key?(text) ? text : DIRECTIONS.key(text)
  end

  attr_reader :id, :name, :description, :exits, :items
  # What happens when somebody uses an item here: item id => Effect.
  attr_reader :uses
  # What people can do here without an item, and what happens to those who come
  # here: name => Effect.
  attr_reader :actions, :enter
  # How the exits change for players who did or carry something: key => exits. An
  # exit without a destination takes away the one in that direction.
  attr_reader :exits_after

  def initialize(id, name, description, exits, items = [], safe: false, dark: false, uses: {}, actions: {}, enter: {}, exits_after: {}, treasury: false, description_after: {})
    @id = id
    @name = name
    @description = description
    @exits = exits
    @items = items
    @safe = safe
    @dark = dark
    @uses = uses
    @actions = actions
    @enter = enter
    @exits_after = exits_after
    @treasury = treasury
    @description_after = description_after
  end

  # Nobody can fight in a safe location.
  def safe?
    @safe
  end

  # Nobody can see anything in a dark location without a light.
  def dark?
    @dark
  end

  # Treasures that people leave here count for their score forever.
  def treasury?
    @treasury
  end

  def exits_for(player)
    @exits_after.reduce(@exits) do |exits, (key, changes)|
      next exits unless player.meets?(key)
      exits.reject { |way| way.direction && changes.any? { |c| c.direction == way.direction } } + changes.select(&:destination)
    end
  end

  # Everything that somebody can do here: [key, Effect].
  def effects
    [@uses, @actions, @enter].flat_map { |effects| effects.map { |name, effect| ["location/#{@id}/#{name}", effect] } }
  end

  # All locations that players can get to from here, one way or another.
  def destinations
    ways = @exits + @exits_after.values.flatten
    (ways.map(&:destination) + effects.map { |_, effect| effect.to }).compact.uniq
  end

  # Where one can go without a key, and without having done anything.
  def open_destinations
    @exits.reject(&:keys).map(&:destination).uniq
  end

  def to_s
    @name
  end
end
