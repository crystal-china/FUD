require "http/server"
require "./fud/version"
require "./fud/download_handler"
require "./fud/image_type"
require "./fud/saved_file"
require "./fud/upload_handler"

module FUD
  def self.server(
    directory : String,
    *,
    url_prefix : String = "/files",
    public_base_url : String? = nil,
    max_upload_size : Int64 = 5_i64 * 1024 * 1024,
  ) : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Storage directory does not exist: #{directory}")
    end

    prefix = url_prefix.strip.strip('/')
    url_prefix = prefix.empty? ? "/files" : "/#{prefix}"
    public_base_url = public_base_url.try(&.strip.rstrip('/'))

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    handlers = [] of HTTP::Handler
    handlers << UploadHandler.new(
      directory,
      public_base_url: public_base_url,
      url_prefix: url_prefix,
      max_size: max_upload_size,
    )

    handlers << DownloadHandler.new(
      File.join(directory, "files"),
      url_prefix: url_prefix
    )

    HTTP::Server.new(handlers)
  end
end
