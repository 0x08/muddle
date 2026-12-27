require "minitest/autorun"
require "tmpdir"
require_relative "../lib/muddle/state_file"

class StateFileTest < Minitest::Test
  def with_path
    Dir.mktmpdir { |directory| yield File.join(directory, "state.yaml") }
  end

  def test_save_and_load
    with_path do |path|
      assert_nil StateFile.new(path).load
      file = StateFile.new(path)
      file.save("npcs" => { "sailor" => "beach" })
      file.save("npcs" => { "sailor" => "north_beach" })
      assert_equal({ "version" => 1, "npcs" => { "sailor" => "north_beach" } }, StateFile.new(path).load)
      assert_equal 0o600, File.stat(path).mode & 0o777
      assert_equal [path], Dir.glob("#{File.dirname(path)}/*")
    end
  end

  def test_unusable_files_are_refused
    with_path do |path|
      ["", "version: 2", "just text", "a: [", "--- !ruby/object:Object {}"].each do |content|
        File.write(path, content)
        assert_raises(StandardError, content) { StateFile.new(path).load }
        assert_equal content, File.read(path)
      end
    end
  end
end
