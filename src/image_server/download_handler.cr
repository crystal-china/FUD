module ImageServer
  class DownloadHandler < HTTP::StaticFileHandler
    def initialize(directory : String, *, url_prefix : String)
      @url_prefix = url_prefix.rstrip('/')
      super(directory, fallthrough: false, directory_listing: false)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = Path.posix(URI.decode(context.request.path)).expand("/").to_s
      return call_next(context) unless path.starts_with?("#{@url_prefix}/")

      super
    end

    protected def request_path(path : String) : String
      Path.posix(path).expand("/").to_s.lchop(@url_prefix)
    end
  end
end
