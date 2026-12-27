require "yaml"

# Keeps the state of the world in a YAML file.
class StateFile
  VERSION = 2 # version 1 had no accounts yet; its world can still be used

  def initialize(path)
    @path = path
    @saved = nil
  end

  # Returns the saved state, or nil if there is none yet. A file that can't be
  # understood raises an error rather than being overwritten with a new world.
  def load
    return unless File.exist?(@path)
    state = YAML.safe_load_file(@path)
    unless state.is_a?(Hash) && [1, VERSION].include?(state["version"])
      raise "#{@path} is not a saved world of version #{VERSION}"
    end
    state
  end

  # Writes to a temporary file first, so a crash can't leave half a file.
  def save(state)
    content = YAML.dump({ "version" => VERSION }.merge(state))
    return if content == @saved
    temporary = "#{@path}.tmp"
    File.open(temporary, "w", 0o600) do |file|
      file.write(content)
      file.fsync
    end
    File.rename(temporary, @path)
    @saved = content
  end
end
