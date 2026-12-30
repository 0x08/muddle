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
      assert_equal({ "version" => 3, "npcs" => { "sailor" => "north_beach" } }, StateFile.new(path).load)
      assert_equal 0o600, File.stat(path).mode & 0o777
      assert_equal [path], Dir.glob("#{File.dirname(path)}/*.*")
    end
  end

  def test_unusable_files_are_refused
    with_path do |path|
      ["", "version: 4", "just text", "a: [", "--- !ruby/object:Object {}"].each do |content|
        File.write(path, content)
        assert_raises(StandardError, content) { StateFile.new(path).load }
        assert_equal content, File.read(path)
      end
    end
  end

  def test_an_older_version_is_always_backed_up
    with_path do |path|
      file = StateFile.new(path)
      2.times { |i| file.save("day" => i) } # makes a backup
      File.write(path, YAML.dump("version" => 2, "day" => "old"))
      assert_equal "old", StateFile.new(path, clock: Clock.new(Time.now + 5)).load["day"]
      assert_equal [0, "old"], backups(path).map { |f| YAML.load_file(f)["day"] }
    end
  end

  Clock = Struct.new(:now)

  def backups(path) = Dir.glob("#{File.dirname(path)}/backups/*").sort

  def test_backups
    with_path do |path|
      clock = Clock.new(Time.utc(2026, 12, 1, 12))
      file = StateFile.new(path, clock: clock)
      file.save("day" => 1)
      assert_empty backups(path) # nothing to lose yet
      file.save("day" => 1.5)
      assert_equal ["2026-12-01T120000.yaml"], backups(path).map { |f| File.basename(f) }
      assert_equal 1, YAML.load_file(backups(path).first)["day"]
      assert_equal 0o600, File.stat(backups(path).first).mode & 0o777
      (2..20).each do |day|
        clock.now += 23 * 60 * 60
        file.save("day" => day - 0.5) # too early for the next backup
        clock.now += 60 * 60
        file.save("day" => day)
      end
      assert_equal 15, backups(path).size # today and the past 14 days
      assert_equal 19.5, YAML.load_file(backups(path).last)["day"]

      clock.now += 30 * 60
      StateFile.new(path, clock: clock).load
      assert_equal 15, backups(path).size # restarting often doesn't matter
      clock.now += 60 * 60
      StateFile.new(path, clock: clock).load
      assert_equal 20, YAML.load_file(backups(path).last)["day"]
    end
  end
end
