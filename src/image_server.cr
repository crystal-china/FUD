require "http/server"
require "./image_server/version"

module ImageServer
  def self.server(directory : String) : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Image directory does not exist: #{directory}")
    end

    HTTP::Server.new([
      HTTP::StaticFileHandler.new(
        directory,
        fallthrough: false,
        directory_listing: false
      ),
    ])
  end
end
