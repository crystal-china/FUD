require "./spec_helper"
require "file_utils"
require "wait_group"

private class PausedUploadBody < IO
  @finished = false

  def initialize(@started : Channel(Nil), @release : Channel(Nil))
  end

  def read(slice : Bytes) : Int32
    return 0 if slice.empty? || @finished
    @finished = true
    @started.send(nil)
    @release.receive
    0
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only body")
  end
end

private class FailingUploadNextHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    raise ArgumentError.new("Downstream error")
  end
end

private class FailingUploadResponse < HTTP::Server::Response
  getter writes = 0

  def initialize(@failure : Exception)
    super(IO::Memory.new)
  end

  def write(slice : Bytes) : Nil
    @writes += 1

    raise @failure
  end
end

private class InterruptedUploadBody < IO
  def initialize(prefix : String, @failure : Exception)
    @prefix = IO::Memory.new(prefix)
  end

  def read(slice : Bytes) : Int32
    return 0 if slice.empty?

    count = @prefix.read(slice)

    raise @failure if count == 0

    count
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only body")
  end
end

private def with_upload_handler(*, max_size = 1024_i64, max_uploads = FUD::DEFAULT_MAX_UPLOADS, download_base_url : String? = nil, download_prefix : String = "/files", &)
  directory = File.tempname("fud-http-upload")
  Dir.mkdir(directory)
  server = FUD.server(
    directory,
    download_base_url: download_base_url,
    max_upload_size: max_size,
    max_uploads: max_uploads,
    download_prefix: download_prefix,
  )
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  Fiber.yield
  yield "http://#{address}", directory
ensure
  server.try(&.close)
  FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
end

private def upload_body(content, *, field = "file")
  "--fud-boundary\r\nContent-Disposition: form-data; name=\"#{field}\"; filename=\"test.png\"\r\nContent-Type: image/png\r\n\r\n#{content}\r\n--fud-boundary--\r\n"
end

private def upload_headers
  HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=fud-boundary"}
end

describe FUD::UploadHandler do
  it "rejects extensions over 64 bytes without leaving files" do
    with_upload_handler do |url, directory|
      filenames = {"file.#{"a" * 64}", "file#{".png" * 17}", "file.#{"中" * 22}"}

      filenames.each do |filename|
        body = upload_body("content").sub("filename=\"test.png\"", "filename=\"#{filename}\"")
        response = HTTP::Client.post(
          "#{url}/upload",
          headers: upload_headers,
          body: body,
        )

        response.status_code.should eq(400)
        Dir.children(File.join(directory, "tmp")).should be_empty
        Dir.children(File.join(directory, "files")).should be_empty
      end
    end
  end

  it "uses header detection for a file without an extension and preserves the download type" do
    with_upload_handler do |url|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      body = upload_body(content).sub("filename=\"test.png\"", "filename=\"picture\"")
      response = HTTP::Client.post(
        "#{url}/upload",
        headers: upload_headers,
        body: body,
      )
      result = JSON.parse(response.body)
      path = result["url"].as_s
      download = HTTP::Client.get("#{url}#{path}")

      response.status_code.should eq(201)
      path.should end_with(".png")
      result["mime_type"].as_s.should eq("image/png")
      download.headers["Content-Type"].should eq("image/png")
      download.body.should eq(content)
    end
  end

  it "uses filename MIME mappings without trusting upload content or MIME headers" do
    with_upload_handler do |url|
      content = "not an image"
      filenames = ["photo.PNG", "icon.SVG", "manual.pdf", "archive.ZIP", "report.docx", "table.xlsx",
                   "video.mp4", "audio.flac", "photo.avif", "notes.txt", "backup.tar.gz", "backup.zst",
                   "archive.fud-unknown", "no-extension", ""]

      filenames.each do |filename|
        body = upload_body(content).sub("filename=\"test.png\"", "filename=\"#{filename}\"")
        response = HTTP::Client.post(
          "#{url}/upload",
          headers: upload_headers,
          body: body,
        )
        result = JSON.parse(response.body)
        extension = File.extname(filename).downcase
        mime_type = MimeGuess::MIME_TYPES[extension]? || "application/octet-stream"
        extension = ".bin" if extension.empty?
        path = result["url"].as_s

        response.status_code.should eq(201)
        File.extname(path).should eq(extension)

        if filename == "backup.tar.gz"
          path.ends_with?(".tar.gz").should be_true
        end

        result["mime_type"].as_s.should eq(mime_type)

        download = HTTP::Client.get("#{url}#{path}")

        download.status_code.should eq(200)
        download.body.should eq(content)
        download.headers["Content-Type"].should eq(mime_type)

        HTTP::Client.head("#{url}#{path}").headers["Content-Type"].should eq(mime_type)

        partial = HTTP::Client.get(
          "#{url}#{path}",
          headers: HTTP::Headers{"Range" => "bytes=0-2"},
        )

        partial.status_code.should eq(206)
        partial.body.should eq("not")
        partial.headers["Content-Type"].should eq(mime_type)
      end
    end
  end

  it "preserves accepted files and propagates success response write failures" do
    {IO::TimeoutError.new("Response timed out"), ArgumentError.new("Response failed")}.each do |failure|
      with_upload_handler do |_, directory|
        handler = FUD::UploadHandler.new(
          directory,
          download_prefix: "/files",
          max_size: 1024_i64,
          max_uploads: 1,
        )
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
        request = HTTP::Request.new(
          "POST",
          "/upload",
          upload_headers,
          IO::Memory.new(upload_body(content)),
        )
        response = FailingUploadResponse.new(failure)
        context = HTTP::Server::Context.new(request, response)

        expect_raises(Exception) { handler.call(context) }.same?(failure).should be_true
        response.status_code.should eq(201)
        response.writes.should eq(1)
        Dir.glob(File.join(directory, "files", "**", "*.png")).size.should eq(1)
        Dir.children(File.join(directory, "tmp")).should be_empty

        response = HTTP::Server::Response.new(IO::Memory.new)
        request = HTTP::Request.new(
          "POST",
          "/upload",
          upload_headers,
          IO::Memory.new(upload_body(content)),
        )

        handler.call(HTTP::Server::Context.new(request, response))

        response.status_code.should eq(201)
        Dir.glob(File.join(directory, "files", "**", "*.png")).size.should eq(2)
      end
    end
  end

  it "rejects excess concurrent uploads and releases the slot after failure" do
    with_upload_handler do |_, directory|
      handler = FUD::UploadHandler.new(
        directory,
        download_prefix: "/files",
        max_size: 1024_i64,
        max_uploads: 1,
      )
      handler.next = FUD::DownloadHandler.new(File.join(directory, "files"), download_prefix: "/files")
      started = Channel(Nil).new
      release = Channel(Nil).new
      request = HTTP::Request.new("POST", "/upload", upload_headers, PausedUploadBody.new(started, release))
      WaitGroup.wait do |wg|
        wg.spawn do
          handler.call(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))
        end
        started.receive
        response = HTTP::Server::Response.new(IO::Memory.new)
        handler.call(HTTP::Server::Context.new(HTTP::Request.new("POST", "/upload"), response))
        response.status_code.should eq(503)
        response.headers["Retry-After"].should eq("1")
        response = HTTP::Server::Response.new(IO::Memory.new)
        handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", "/files/missing"), response))
        response.status_code.should eq(404)
        release.send(nil)
      end
      response = HTTP::Server::Response.new(IO::Memory.new)
      handler.call(HTTP::Server::Context.new(HTTP::Request.new("POST", "/upload"), response))
      response.status_code.should eq(400)
    end
  end

  it "rejects invalid limits when the upload handler is constructed directly" do
    {0_i64, -1_i64}.each do |size|
      expect_raises(ArgumentError, "Maximum upload size must be positive") do
        FUD::UploadHandler.new(".", download_prefix: "/files", max_size: size)
      end
    end
    {Time::Span.zero, -1.second}.each do |timeout|
      expect_raises(ArgumentError, "Upload timeout must be positive") do
        FUD::UploadHandler.new(".", download_prefix: "/files", max_size: 1024_i64, upload_timeout: timeout)
      end
    end
  end

  it "rejects nonpositive concurrency when the upload handler is constructed directly" do
    {0, -1}.each do |max_uploads|
      expect_raises(ArgumentError, "MAX_UPLOADS must be positive") do
        FUD::UploadHandler.new(".", download_prefix: "/files", max_size: 1024_i64, max_uploads: max_uploads)
      end
    end
  end

  {
    {"images", "/images/"},
    {"/images/", "/images/"},
    {" images/ ", "/images/"},
    {"", "/"},
    {" ", "/"},
    {"/", "/"},
    {"///", "/"},
  }.each do |prefix, expected|
    it "uses normalized prefix #{prefix.inspect} for upload results and downloads" do
      with_upload_handler(download_prefix: prefix) do |url|
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body(content))
        response.status_code.should eq(201)
        path = JSON.parse(response.body)["url"].as_s
        path.should start_with(expected)
        path.should_not start_with("/files/") if expected == "/"
        path.should_not start_with("//")
        HTTP::Client.get("#{url}#{path}").body.should eq(content)
      end
    end
  end

  it "returns root download URLs with a public base URL" do
    with_upload_handler(
      download_prefix: "/",
      download_base_url: "https://files.example/",
    ) do |url|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      response = HTTP::Client.post(
        "#{url}/upload",
        headers: upload_headers,
        body: upload_body(content),
      )

      response.status_code.should eq(201)

      result = JSON.parse(response.body)
      download_url = result["url"].as_s
      path = URI.parse(download_url).path

      download_url.should eq("https://files.example#{path}")
      path.should_not start_with("/files/")
      path.should_not start_with("//")
      HTTP::Client.get("#{url}#{path}").body.should eq(content)
    end
  end

  it "does not turn downstream handler errors into upload errors" do
    handler = FUD::UploadHandler.new(".", download_prefix: "/files", max_size: 1024_i64)
    handler.next = FailingUploadNextHandler.new
    context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/other"), HTTP::Server::Response.new(IO::Memory.new))

    expect_raises(ArgumentError, "Downstream error") do
      handler.call(context)
    end
  end

  {nil, "", " ", "https://files.example/", " https://files.example/ "}.each do |base_url|
    it "publishes an uploaded file with public base URL #{base_url.inspect}" do
      with_upload_handler(download_base_url: base_url) do |url|
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body(content))
        response.status_code.should eq(201)
        response.headers["Connection"]?.should_not eq("close")
        result = JSON.parse(response.body)
        result["url"].as_s.should start_with("#{base_url.try(&.strip.rstrip('/'))}/files/")
        result["size"].as_i.should eq(content.bytesize)
        result["mime_type"].as_s.should eq("image/png")
        path = URI.parse(result["url"].as_s).path
        HTTP::Client.get("#{url}#{path}").body.should eq(content)
      end
    end
  end

  it "normalizes the download base URL before returning an upload URL" do
    with_upload_handler(
      download_base_url: " HTTPS://FILES.EXAMPLE:443/community/temp/../ ",
    ) do |url|
      response = HTTP::Client.post(
        "#{url}/upload",
        headers: upload_headers,
        body: upload_body("content"),
      )

      response.status_code.should eq(201)
      JSON.parse(response.body)["url"].as_s.should start_with("https://files.example/community/files/")
    end
  end

  {false, true}.each do |chunked|
    it "reuses the connection after a single upload with chunked=#{chunked}" do
      with_upload_handler do |url|
        socket = TCPSocket.new("127.0.0.1", URI.parse(url).port.not_nil!)
        socket.read_timeout = 2.seconds
        body = upload_body("\x89PNG\r\n\x1a\n\x00\x00\x00\x0d")
        framing = chunked ? "Transfer-Encoding: chunked" : "Content-Length: #{body.bytesize}"
        socket << "POST /upload HTTP/1.1\r\nHost: localhost\r\n#{framing}\r\nContent-Type: multipart/form-data; boundary=fud-boundary\r\n\r\n"
        socket << (chunked ? "#{body.bytesize.to_s(16)}\r\n#{body}\r\n0\r\n\r\n" : body)
        socket.flush
        response = HTTP::Client::Response.from_io(socket)
        response.status_code.should eq(201)
        response.headers["Connection"]?.should_not eq("close")

        path = JSON.parse(response.body)["url"].as_s
        socket << "GET #{path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        socket.flush
        HTTP::Client::Response.from_io(socket).status_code.should eq(200)
      ensure
        socket.try(&.close)
      end
    end
  end

  it "rejects additional files and fields and removes the first saved file" do
    with_upload_handler(max_size: 12_i64) do |url, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      {"file", "other"}.each do |field|
        body = upload_body(content).sub("--fud-boundary--\r\n", "") + upload_body("ignored", field: field)
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: body)
        response.status_code.should eq(400)
        response.headers["Connection"].should eq("close")
        JSON.parse(response.body)["error"].as_s.should eq("Invalid multipart upload")
        Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
        Dir.children(File.join(directory, "tmp")).should be_empty
      end
    end
  end

  it "rejects disconnects during file or epilogue transfer and releases the upload slot" do
    {false, true}.each do |chunked|
      {false, true}.each do |complete_part|
        with_upload_handler(max_uploads: 1) do |url, directory|
          content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
          body = upload_body(content)
          body = body.sub("\r\n--fud-boundary--\r\n", "") unless complete_part
          framing = chunked ? "Transfer-Encoding: chunked" : "Content-Length: #{body.bytesize + 100}"
          socket = TCPSocket.new("127.0.0.1", URI.parse(url).port.not_nil!)
          socket.read_timeout = 2.seconds

          socket << "POST /upload HTTP/1.1\r\nHost: localhost\r\n#{framing}\r\nContent-Type: multipart/form-data; boundary=fud-boundary\r\nConnection: close\r\n\r\n"
          socket << (chunked ? "#{body.bytesize.to_s(16)}\r\n#{body}\r\n" : body)
          socket.flush
          socket.close_write

          response = HTTP::Client::Response.from_io(socket)

          response.status_code.should eq(400)
          socket.read_byte.should be_nil
          Dir.children(File.join(directory, "tmp")).should be_empty
          Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty

          response = HTTP::Client.post(
            "#{url}/upload",
            headers: upload_headers,
            body: upload_body(content),
          )

          response.status_code.should eq(201)
        ensure
          socket.try(&.close)
        end
      end
    end
  end

  it "aborts multipart cleanup without consuming the rest of an oversized file" do
    with_upload_handler do |_, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      body = upload_body(content + "x" * (128 * 1024))
      source = IO::Memory.new(body)
      request = HTTP::Request.new("POST", "/upload", headers: upload_headers, body: source)
      output = IO::Memory.new
      context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(output))
      handler = FUD::UploadHandler.new(directory, download_prefix: "/files", max_size: 1024_i64)

      handler.call(context)
      context.response.close

      context.response.status_code.should eq(413)
      context.response.headers["Connection"].should eq("close")
      source.pos.should be < body.bytesize
      output.to_s.should contain("File exceeds 1024 bytes")
      Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "rejects an oversized Content-Length without reading the body" do
    with_upload_handler do |_, directory|
      source = IO::Memory.new("unread")
      headers = upload_headers
      headers["Content-Length"] = (1024_i64 + FUD::DEFAULT_REQUEST_OVERHEAD + 1).to_s
      request = HTTP::Request.new("POST", "/upload", headers: headers, body: source)
      context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
      handler = FUD::UploadHandler.new(directory, download_prefix: "/files", max_size: 1024_i64)

      handler.call(context)

      context.response.status_code.should eq(413)
      source.pos.should eq(0)
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "cleans up rejected requests and permits the next upload" do
    with_upload_handler(max_size: 12_i64, max_uploads: 1) do |url, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"

      HTTP::Client.get("#{url}/upload").status_code.should eq(405)

      {
        {upload_body("x" * 13), 413},
        {upload_body("text", field: "other"), 400},
        {"--fud-boundary--\r\n", 400},
      }.each do |body, status|
        response = HTTP::Client.post(
          "#{url}/upload",
          headers: upload_headers,
          body: body,
        )

        response.status_code.should eq(status)
        response.headers["Connection"].should eq("close")
        Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
        Dir.children(File.join(directory, "tmp")).should be_empty

        response = HTTP::Client.post(
          "#{url}/upload",
          headers: upload_headers,
          body: upload_body(content),
        )
        saved = File.join(directory, JSON.parse(response.body)["url"].as_s.lchop('/'))

        response.status_code.should eq(201)
        File.delete(saved)
      end
    end
  end

  it "cleans up interrupted file and epilogue reads and releases the upload slot" do
    content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
    body = upload_body(content)

    {body.sub("\r\n--fud-boundary--\r\n", ""), body}.each do |prefix|
      {
        {IO::TimeoutError.new("Read timed out"), 408},
        {IO::EOFError.new("Client disconnected"), 400},
        {IO::Error.new("Connection reset"), nil},
      }.each do |failure, status|
        with_upload_handler do |_, directory|
          handler = FUD::UploadHandler.new(
            directory,
            download_prefix: "/files",
            max_size: 1024_i64,
            max_uploads: 1,
          )
          response = HTTP::Server::Response.new(IO::Memory.new)
          request = HTTP::Request.new(
            "POST",
            "/upload",
            upload_headers,
            InterruptedUploadBody.new(prefix, failure),
          )
          context = HTTP::Server::Context.new(request, response)

          if status
            handler.call(context)
            response.status_code.should eq(status)
            response.headers["Connection"].should eq("close")
          else
            expect_raises(IO::Error) { handler.call(context) }.same?(failure).should be_true
          end

          Dir.children(File.join(directory, "tmp")).should be_empty
          Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty

          response = HTTP::Server::Response.new(IO::Memory.new)
          request = HTTP::Request.new("POST", "/upload", upload_headers, body)

          handler.call(HTTP::Server::Context.new(request, response))

          response.status_code.should eq(201)
        end
      end
    end
  end

  it "enforces the complete request limit including epilogue for fixed and chunked bodies" do
    {false, true}.each do |chunked|
      {-1, 0, 1}.each do |extra|
        with_upload_handler(max_size: 12_i64, max_uploads: 1) do |url, directory|
          content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
          body = upload_body(content)
          limit = 12 + FUD::DEFAULT_REQUEST_OVERHEAD
          body += "x" * (limit + extra - body.bytesize).to_i
          response = HTTP::Client.post(
            "#{url}/upload",
            headers: upload_headers,
            body: chunked ? IO::Memory.new(body) : body,
          )

          response.status_code.should eq(extra > 0 ? 413 : 201)
          Dir.children(File.join(directory, "tmp")).should be_empty
          Dir.glob(File.join(directory, "files", "**", "*.png")).size.should eq(extra > 0 ? 0 : 1)

          if extra > 0
            response = HTTP::Client.post(
              "#{url}/upload",
              headers: upload_headers,
              body: upload_body(content),
            )

            response.status_code.should eq(201)
          end
        end
      end
    end
  end

  it "cleans up and releases the upload slot when storage publication fails" do
    with_upload_handler do |_, directory|
      handler = FUD::UploadHandler.new(
        directory,
        download_prefix: "/files",
        max_size: 1024_i64,
        max_uploads: 1,
      )
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      files = File.join(directory, "files")
      request = HTTP::Request.new("POST", "/upload", upload_headers, upload_body(content))
      response = HTTP::Server::Response.new(IO::Memory.new)

      Dir.delete(files)
      File.write(files, "storage unavailable")

      handler.call(HTTP::Server::Context.new(request, response))

      response.status_code.should eq(500)
      response.headers["Connection"].should eq("close")
      Dir.children(File.join(directory, "tmp")).should be_empty
      File.read(files).should eq("storage unavailable")
      File.delete(files)
      Dir.mkdir(files)

      request = HTTP::Request.new("POST", "/upload", upload_headers, upload_body(content))
      response = HTTP::Server::Response.new(IO::Memory.new)

      handler.call(HTTP::Server::Context.new(request, response))

      response.status_code.should eq(201)
    end
  end

  it "removes the saved file if its closing boundary is malformed" do
    with_upload_handler do |url, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      first = upload_body(content)
      body = first.sub("--fud-boundary--\r\n", "--fud-boundary")
      response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: body)
      response.status_code.should eq(400)
      Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "bounds multipart preamble and part headers before reading the file" do
    content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
    padding = "x" * (140 * 1024)

    {padding + upload_body(content), upload_body(content).sub("filename=\"test.png\"", "filename=\"#{padding}.png\"")}.each do |body|
      with_upload_handler do |url, directory|
        response = HTTP::Client.post(
          "#{url}/upload",
          headers: upload_headers,
          body: IO::Memory.new(body),
        )

        response.status_code.should eq(413)
        Dir.children(File.join(directory, "tmp")).should be_empty
        Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
      end
    end
  end
end
