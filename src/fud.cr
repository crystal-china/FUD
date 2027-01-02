require "http/server"
require "mime_guess"
require "./fud/version"
require "./fud/download_handler"
require "./fud/saved_file"
require "./fud/limited_body"
require "./fud/upload_handler"
require "./fud/server"

module FUD
  DEFAULT_STORAGE_DIR      = "./data"
  DEFAULT_DOWNLOAD_PREFIX  = "/files"
  DEFAULT_MAX_UPLOAD_SIZE  = 5_i64 * 1024 * 1024
  DEFAULT_REQUEST_OVERHEAD = 128_i64 * 1024
  DEFAULT_MAX_UPLOADS      = 16
  DEFAULT_UPLOAD_TIMEOUT   = 60.seconds
  DEFAULT_READ_TIMEOUT     = 30.seconds
  DEFAULT_WRITE_TIMEOUT    = 30.seconds
  DEFAULT_CACHE_CONTROL    = "public, max-age=0, must-revalidate"

  def self.server(
    directory : String,
    *,
    download_prefix : String = DEFAULT_DOWNLOAD_PREFIX,
    download_base_url : String? = nil,
    max_upload_size : Int64 = DEFAULT_MAX_UPLOAD_SIZE,
    max_uploads : Int32 = DEFAULT_MAX_UPLOADS,
    upload_timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT,
    read_timeout : Time::Span = DEFAULT_READ_TIMEOUT,
    write_timeout : Time::Span = DEFAULT_WRITE_TIMEOUT,
    cache_control : String = DEFAULT_CACHE_CONTROL,
  ) : Server
    # 空字符串，"" " " 或 "/", download_prefix 都是 "", 其他就是正常规范化，额外移除尾部的 /
    download_prefix = Path.posix(download_prefix.strip).expand("/").to_s.rstrip('/')
    download_base_url = download_base_url.try do |value|
      URI.parse(value.strip).normalize.to_s.rstrip('/')
    end

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    handlers = [] of HTTP::Handler
    handlers << UploadHandler.new(
      directory,
      download_base_url: download_base_url,
      download_prefix: download_prefix,
      max_size: max_upload_size,
      max_uploads: max_uploads,
      upload_timeout: upload_timeout,
    )

    handlers << DownloadHandler.new(
      File.join(directory, "files"),
      download_prefix: download_prefix,
      cache_control: cache_control
    )

    Server.new(
      handlers,
      read_timeout: read_timeout,
      write_timeout: write_timeout
    )
  end
end
