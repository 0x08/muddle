require_relative "item"

# Lets everyone around it see in dark locations.
class Light < Item
  def details
    "It gives light."
  end
end
