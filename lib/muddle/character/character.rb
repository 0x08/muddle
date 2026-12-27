class Character
  attr_reader :name
  attr_accessor :location

  def initialize(name, location)
    @name = name
    @location = location
  end

  def to_s
    @name
  end
end
