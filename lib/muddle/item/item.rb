class Item
  attr_reader :id, :name, :description
  # Tells apart items of the same kind, e.g. "beach/rusty_sword/1" for the first
  # sword that the configuration puts on the beach. Used to save the world.
  attr_accessor :key

  def initialize(id, name, description)
    @id = id
    @name = name
    @description = description
  end

  def to_s
    @name
  end
end
