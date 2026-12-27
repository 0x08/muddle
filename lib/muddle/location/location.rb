class Location
  DIRECTIONS = {
    "n" => "north", "e" => "east", "s" => "south", "w" => "west",
    "ne" => "northeast", "se" => "southeast", "sw" => "southwest", "nw" => "northwest",
    "u" => "up", "d" => "down",
  }.freeze
  OPPOSITES = %w[n s e w ne sw nw se u d].each_slice(2).flat_map { |a, b| [[a, b], [b, a]] }.to_h.freeze

  # A way out: the id of the location it leads to, and one of the DIRECTIONS
  # above or nil.
  Exit = Struct.new(:destination, :direction)

  # Turns "n" or "north" into "n"; nil if it isn't a direction.
  def self.direction(text)
    text = text.downcase
    DIRECTIONS.key?(text) ? text : DIRECTIONS.key(text)
  end

  attr_reader :id, :name, :description, :exits, :items

  def initialize(id, name, description, exits, items = [], safe: false)
    @id = id
    @name = name
    @description = description
    @exits = exits
    @items = items
    @safe = safe
  end

  # Nobody can fight in a safe location.
  def safe?
    @safe
  end

  def destinations
    @exits.map(&:destination).uniq
  end

  def to_s
    @name
  end
end
