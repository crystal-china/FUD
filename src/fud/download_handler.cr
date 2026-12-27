module FUD
  class DownloadHandler < HTTP::StaticFileHandler
    def initialize(directory : String, *, url_prefix : String, @cache_control : String = "public, max-age=0, must-revalidate")
      @url_prefix = url_prefix.rstrip('/')
      super(directory, fallthrough: false, directory_listing: false)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = Path.posix(URI.decode(context.request.path)).expand("/").to_s
      return call_next(context) unless path.starts_with?("#{@url_prefix}/")

      context.response.headers["X-Content-Type-Options"] = "nosniff"
      context.response.headers["Content-Security-Policy"] = "sandbox; default-src 'none'"
      super
    end

    protected def request_path(path : String) : String
      Path.posix(path).expand("/").to_s.lchop(@url_prefix)
    end

    private def serve_file_with_cache(context, file_info, file_path)
      context.response.headers["Cache-Control"] = @cache_control
      super
    end
  end
end
