module ImageServer
  class DownloadHandler < HTTP::StaticFileHandler
    def initialize(directory : String)
      super(directory, fallthrough: false, directory_listing: false)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = Path.posix(URI.decode(context.request.path)).expand("/").to_s
      return call_next(context) unless path.starts_with?("/files/")

      super
    end
  end
end
