require_relative "item"

# Anything that restores health and is gone afterwards, potions included.
class Food < Item
  attr_reader :heals

  def initialize(id, name, description, heals)
    super(id, name, description)
    @heals = heals
  end

  def details
    "Restores #{heals} health."
  end
end
