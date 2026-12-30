require_relative "configuration"

# Finds and reads the world files.
module Worlds
  # The path is a world file, or a directory with either a directory for every
  # world, in which it's called world.yaml, or else just world files.
  def self.files(path)
    return [path] if File.file?(path)
    nested = Dir.glob(File.join(path, "*", "world.yaml")).sort
    nested.empty? ? Dir.glob(File.join(path, "*.yaml")).sort : nested
  end

  # A mistake in one of several worlds shouldn't keep people out of the others,
  # so that one is left out.
  def self.load(path, logger:)
    files = files(path)
    worlds = files.filter_map do |file|
      world = Configuration.new(logger: logger)
      world.parse(file)
      world
    rescue => e
      raise if files.size == 1
      logger.error("#{file} is left out: #{e.message}")
      nil
    end
    worlds.group_by(&:id).each { |id, same| raise "There are #{same.size} worlds with the id #{id}" if same.size > 1 }
    worlds
  end
end
