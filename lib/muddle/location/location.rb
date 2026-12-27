class Location
  attr_reader :id, :name, :description, :destinations, :items

  def initialize(id, name, description, destinations, items = [])
    @id = id
    @name = name
    @description = description
    @destinations = destinations
    @items = items
  end

  def to_s
    @name
  end
end
