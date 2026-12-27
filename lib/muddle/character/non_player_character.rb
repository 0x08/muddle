require_relative "character"

class NonPlayerCharacter < Character
  attr_reader :id, :description, :hitpoints
  # When this character next wanders off; managed by the engine.
  attr_accessor :next_move_at

  def initialize(id, name, description, hitpoints, location)
    super(name, location)
    @id = id
    @description = description
    @hitpoints = hitpoints
  end
end
