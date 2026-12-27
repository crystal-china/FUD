require "http/server"
require "./fud/version"
require "./fud/download_handler"
require "./fud/image_type"
require "./fud/upload"
require "./fud/limited_body"
require "./fud/upload_handler"

module FUD
  def self.server(
    directory : String,
    *,
    url_prefix : String = "/files",
    public_base_url : String? = nil,
    max_upload_size : Int64 = 5_i64 * 1024 * 1024,
    max_request_size : Int64 = max_upload_size + 128 * 1024,
    max_uploads : Int32 = 4,
  ) : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Storage directory does not exist: #{directory}")
    end

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    handlers = [] of HTTP::Handler
    if public_base_url
      handlers << UploadHandler.new(
        directory,
        public_base_url: public_base_url,
        url_prefix: url_prefix.rstrip('/'),
        max_size: max_upload_size,
        max_request_size: max_request_size,
        max_uploads: max_uploads,
      )
    end
    handlers << DownloadHandler.new(File.join(directory, "files"), url_prefix: url_prefix)
    HTTP::Server.new(handlers)
  end
end
