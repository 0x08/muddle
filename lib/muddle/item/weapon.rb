require_relative "item"

class Weapon < Item
  attr_reader :damage

  def initialize(id, name, description, damage)
    super(id, name, description)
    @damage = damage
  end
end
