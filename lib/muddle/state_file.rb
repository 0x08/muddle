require "fileutils"
require "yaml"

# Keeps the state of the world in a YAML file, with a copy of every day in the
# directory "backups" next to it.
class StateFile
  VERSION = 3
  # Before several worlds were possible (2), and before accounts (1). The lobby
  # still understands those.
  OLDER_VERSIONS = [1, 2].freeze

  HOUR = 60 * 60
  DAY = 24 * HOUR
  BACKUP_DAYS = 14

  def initialize(path, clock: Time)
    @path = path
    @clock = clock
    @backups = File.join(File.dirname(path), "backups")
    @saved = nil
  end

  # Returns the saved state, or nil if there is none yet. A file that can't be
  # understood raises an error rather than being overwritten with a new world.
  def load
    return unless File.exist?(@path)
    state = YAML.safe_load_file(@path)
    unless state.is_a?(Hash) && [*OLDER_VERSIONS, VERSION].include?(state["version"])
      raise "#{@path} is not a saved world of version #{VERSION}"
    end
    # The world may have changed, so this could be the last good version. It
    # certainly is for an older version of the game.
    back_up(state["version"] == VERSION ? HOUR : 0)
    state
  end

  # Writes to a temporary file first, so a crash can't leave half a file.
  def save(state)
    content = YAML.dump({ "version" => VERSION }.merge(state))
    return if content == @saved
    back_up(DAY)
    write(@path, content)
    @saved = content
  end

  private

  def write(path, content)
    temporary = "#{path}.tmp"
    File.open(temporary, "w", 0o600) do |file|
      file.write(content)
      file.fsync
    end
    File.rename(temporary, path)
  end

  # Copies the current file, unless there is a backup younger than this. The
  # name of a backup is the time (UTC) at which it was made.
  def back_up(interval)
    return unless File.exist?(@path)
    now = @clock.now
    FileUtils.mkdir_p(@backups, mode: 0o700)
    ages = Dir.glob(File.join(@backups, "*.yaml")).to_h { |path| [path, now - File.mtime(path)] }
    return if ages.values.any? { |age| age < interval }
    path = File.join(@backups, "#{now.getutc.strftime("%Y-%m-%dT%H%M%S")}.yaml")
    write(path, File.binread(@path))
    File.utime(now, now, path)
    ages.each { |old, age| File.delete(old) if age > BACKUP_DAYS * DAY }
  end
end
