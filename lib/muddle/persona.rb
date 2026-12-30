# A character of an account. It has the same name in every world, but is a
# different Player in each of them, with its own belongings and progress.
class Persona
  attr_reader :id, :name
  # The Player in every world this character has been to, by the world's id.
  attr_reader :players
  # The same for worlds that aren't running now, as they were saved.
  attr_reader :absent
  # The id of the world it was in most recently, or nil.
  attr_accessor :last_world

  def initialize(id, name)
    @id = id
    @name = name
    @players = {}
    @absent = {}
  end

  def name=(name)
    @name = name
    @players.each_value { |player| player.name = name }
  end
end
