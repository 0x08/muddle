require_relative "item"

class Weapon < Item
  # Added to what every blow does.
  attr_reader :damage

  def initialize(id, name, description, damage)
    super(id, name, description)
    @damage = damage
  end

  def details
    "Damage: #{damage}."
  end
end
