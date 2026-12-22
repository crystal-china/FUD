require "http/server"
require "./image_server/version"
require "./image_server/download_handler"
require "./image_server/image_type"
require "./image_server/upload"

module ImageServer
  def self.server(directory : String, *, url_prefix : String = "/files") : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Image directory does not exist: #{directory}")
    end

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    HTTP::Server.new([DownloadHandler.new(File.join(directory, "files"), url_prefix: url_prefix)])
  end
end
