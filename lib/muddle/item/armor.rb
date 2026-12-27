require_relative "item"

class Armor < Item
  # Taken off the damage of every blow.
  attr_reader :protection

  def initialize(id, name, description, protection)
    super(id, name, description)
    @protection = protection
  end

  def details
    "Protection: #{protection}."
  end
end
