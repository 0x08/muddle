require "minitest/autorun"
require "logger"
require_relative "../lib/muddle/configuration"
require_relative "../lib/muddle/muddle_engine"

# Plays the example world from beginning to end.
class ExampleQuestTest < Minitest::Test
  class FakeClient
    attr_reader :texts

    def initialize = @texts = []
    def deliver(event) = event[:text] && @texts << event[:text]
  end

  def test_the_quest_can_be_solved
    configuration = Configuration.new(logger: Logger.new(nil))
    configuration.parse(File.expand_path("../config/example.yaml", __dir__))
    engine = MuddleEngine.new(configuration, logger: Logger.new(nil))
    player = Player.new("anna", "Anna", configuration.start_location)
    engine.enter(player, FakeClient.new)
    ["get lantern", "s", "e"].each { |text| engine.command(player, text) }
    assert_equal "garden", player.location.id # still locked
    ["s", "get mushroom", "n", "give mushroom to gnome", "e", "get matches", "w", "s", "light the bonfire"].each { |text| engine.command(player, text) }
    assert_equal "who lit the bonfire", player.title, player.client.texts.join("\n")
    ["e", "get spoon", "dig", "w", "n", "n", "drop spoon", "drop button", "score"].each { |text| engine.command(player, text) }
    assert_equal "Your treasures are worth 15 of 15.", player.client.texts.last
  end
end
