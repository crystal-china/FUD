require "http/server"
require "./image_server/version"

module ImageServer
  def self.server(directory : String) : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Image directory does not exist: #{directory}")
    end

    files = HTTP::StaticFileHandler.new(
      directory,
      fallthrough: false,
      directory_listing: false
    )

    HTTP::Server.new do |context|
      if context.request.path.starts_with?("/files/")
        files.call(context)
      else
        context.response.respond_with_status(:not_found)
      end
    end
  end
end
