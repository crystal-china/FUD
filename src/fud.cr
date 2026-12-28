require "http/server"
require "./fud/version"
require "./fud/download_handler"
require "./fud/image_type"
require "./fud/saved_file"

module FUD
  def self.server(directory : String, *, url_prefix : String = "/files") : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Storage directory does not exist: #{directory}")
    end

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    HTTP::Server.new([DownloadHandler.new(File.join(directory, "files"), url_prefix: url_prefix)])
  end
end
