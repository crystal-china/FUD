require "http/formdata"
require "json"

module FUD
  class UploadHandler
    include HTTP::Handler

    def initialize(@directory : String, *, @public_base_url : String, @url_prefix : String, @max_size : Int64)
      uri = URI.parse(@public_base_url)
      unless {"http", "https"}.includes?(uri.scheme) && uri.host && !uri.user && !uri.query && !uri.fragment
        raise ArgumentError.new("PUBLIC_BASE_URL must be an HTTP(S) URL without credentials, query or fragment")
      end
      raise ArgumentError.new("Maximum upload size must be positive") unless @max_size > 0
      @public_base_url = @public_base_url.rstrip('/')
    end

    def call(context : HTTP::Server::Context) : Nil
      return call_next(context) unless context.request.path == "/upload"

      if context.request.method != "POST"
        context.response.headers["Allow"] = "POST"
        return error(context, 405, "Method not allowed")
      end

      upload = nil.as(Upload?)
      HTTP::FormData.parse(context.request) do |part|
        raise ArgumentError.new("Expected one file field") unless part.name == "file" && part.filename && upload.nil?
        upload = Upload.save(part.body, directory: @directory, max_size: @max_size)
      end
      saved = upload || raise ArgumentError.new("Missing file field")
      relative = Path[saved.path].relative_to(Path[@directory] / "files").to_s

      context.response.status_code = 201
      context.response.content_type = "application/json"
      {url: "#{@public_base_url}#{@url_prefix}/#{URI.encode_path(relative)}", size: saved.size, mime_type: saved.mime_type}.to_json(context.response)
    rescue ex : Upload::TooLargeError
      File.delete?(upload.path) if upload
      error(context, 413, ex.message.to_s)
    rescue ex : Upload::UnsupportedTypeError
      File.delete?(upload.path) if upload
      error(context, 415, ex.message.to_s)
    rescue ex : ArgumentError | IO::EOFError | HTTP::FormData::Error | MIME::Multipart::Error
      File.delete?(upload.path) if upload
      error(context, 400, "Invalid multipart upload")
    end

    private def error(context, status, message) : Nil
      context.response.status_code = status
      context.response.content_type = "application/json"
      context.response.headers["Connection"] = "close"
      {error: message}.to_json(context.response)
    end
  end
end
