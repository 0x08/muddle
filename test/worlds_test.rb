require "minitest/autorun"
require "logger"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../lib/muddle/worlds"

class WorldsFilesTest < Minitest::Test
  WORLD = {
    "items" => { "stone" => { "name" => "Stone" } },
    "locations" => { "field" => { "name" => "Field" } },
    "npcs" => { "cow" => { "name" => "Cow", "hitpoints" => 1, "location" => "field" } },
  }.freeze

  def load(files, path = ".")
    Dir.mktmpdir do |directory|
      files.each do |name, content|
        FileUtils.mkdir_p(File.dirname(File.join(directory, name)))
        File.write(File.join(directory, name), content.is_a?(Hash) ? YAML.dump(content) : content)
      end
      Worlds.load(File.join(directory, path), logger: Logger.new(@log = StringIO.new))
    end
  end

  def test_where_worlds_are_found
    { ["a.yaml"] => %w[a], ["b.yaml", "a.yaml"] => %w[a b], ["x/world.yaml", "y/world.yaml", "other.yaml"] => %w[x y],
     ["readme.md"] => [] }.each do |names, ids|
      assert_equal ids, load(names.to_h { |n| [n, WORLD] }).map(&:id), names.inspect
    end
    assert_equal ["b"], load({ "b.yaml" => WORLD, "a.yaml" => WORLD }, "b.yaml").map(&:id)
    assert_empty load({}, "nothing.yaml")
    assert_equal ["mine"], load({ "a.yaml" => WORLD.merge("id" => "mine") }).map(&:id)
  end

  def test_mistakes
    ["a: [", "just text", "", WORLD.merge("npcs" => {}), WORLD.merge("start" => "nowhere")].each do |bad|
      assert_raises(StandardError, bad.inspect) { load({ "a.yaml" => bad }) }
      assert_equal ["b"], load({ "a.yaml" => bad, "b.yaml" => WORLD }).map(&:id)
      assert_match(/a.yaml is left out/, @log.string)
    end
    assert_raises(RuntimeError) { load({ "a.yaml" => WORLD.merge("id" => "b"), "b.yaml" => WORLD }) }
  end
end
