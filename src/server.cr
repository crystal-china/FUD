require "./fud"

directory = ENV.fetch("STORAGE_DIR", FUD::DEFAULT_STORAGE_DIR)
url_prefix = ENV.fetch("URL_PREFIX", FUD::DEFAULT_URL_PREFIX)
max_upload_size = ENV.fetch("MAX_UPLOAD_SIZE", FUD::DEFAULT_MAX_UPLOAD_SIZE.to_s).to_i64
max_uploads = ENV.fetch("MAX_UPLOADS", FUD::DEFAULT_MAX_UPLOADS.to_s).to_i
upload_timeout = ENV["UPLOAD_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_UPLOAD_TIMEOUT
read_timeout = ENV["READ_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_READ_TIMEOUT
write_timeout = ENV["WRITE_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_WRITE_TIMEOUT
cache_control = ENV.fetch("CACHE_CONTROL", FUD::DEFAULT_CACHE_CONTROL)

server = FUD.server(
  directory,
  url_prefix: url_prefix,
  public_base_url: ENV["PUBLIC_BASE_URL"]?,
  max_upload_size: max_upload_size,
  max_uploads: max_uploads,
  upload_timeout: upload_timeout,
  read_timeout: read_timeout,
  write_timeout: write_timeout,
  cache_control: cache_control,
)

address = server.bind_tcp(
  host: ENV.fetch("HOST", "127.0.0.1"),
  port: ENV.fetch("PORT", "8080").to_i
)

Signal::INT.trap { server.close }
Signal::TERM.trap { server.close }

puts "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address}"
server.listen
