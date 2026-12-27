require "http/server"
require "./fud/version"
require "./fud/download_handler"
require "./fud/image_type"
require "./fud/saved_file"
require "./fud/limited_body"
require "./fud/upload_handler"

module FUD
  DEFAULT_STORAGE_DIR      = "./data"
  DEFAULT_URL_PREFIX       = "/files"
  DEFAULT_MAX_UPLOAD_SIZE  = 5_i64 * 1024 * 1024
  DEFAULT_REQUEST_OVERHEAD = 128_i64 * 1024
  DEFAULT_MAX_UPLOADS      = 16

  def self.server(
    directory : String,
    *,
    url_prefix : String = DEFAULT_URL_PREFIX,
    public_base_url : String? = nil,
    max_upload_size : Int64 = DEFAULT_MAX_UPLOAD_SIZE,
    max_request_size : Int64? = nil,
    max_uploads : Int32 = DEFAULT_MAX_UPLOADS,
  ) : HTTP::Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Storage directory does not exist: #{directory}")
    end

    raise ArgumentError.new("Maximum upload size must be positive") if max_upload_size <= 0

    max_request_size ||= max_upload_size + DEFAULT_REQUEST_OVERHEAD

    raise ArgumentError.new("Request limit must exceed file limit") unless max_request_size > max_upload_size
    raise ArgumentError.new("MAX_UPLOADS must be positive") unless max_uploads > 0

    prefix = url_prefix.strip.strip('/')
    url_prefix = prefix.empty? ? DEFAULT_URL_PREFIX : "/#{prefix}"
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
      max_request_size: max_request_size,
      max_uploads: max_uploads,
    )

    handlers << DownloadHandler.new(
      File.join(directory, "files"),
      url_prefix: url_prefix
    )

    HTTP::Server.new(handlers)
  end
end
