require "./spec_helper"

private class SocketOptionsServer < FUD::Server
  getter socket_options = Channel(Bool).new(1)

  private def handle_client(io : IO)
    @socket_options.send(io.is_a?(TCPSocket) && io.tcp_nodelay?)
    super
  end
end

describe FUD do
  it "disables Nagle on accepted TCP connections" do
    handler = HTTP::StaticFileHandler.new(Dir.current)
    server = SocketOptionsServer.new(
      [handler],
      read_timeout: 1.second,
      write_timeout: 1.second,
    )
    address = server.bind_tcp(
      "127.0.0.1",
      0,
    )

    spawn { server.listen }

    HTTP::Client.get("http://#{address}/missing-socket-options-file").status_code.should eq(404)
    server.socket_options.receive.should be_true
  ensure
    server.close if server && !server.closed?
  end

  it "reports a drained closed server with no connections without requiring a grace period" do
    directory = File.tempname("fud-empty-shutdown")
    Dir.mkdir(directory)
    server = FUD.server(directory)
    server.bind_tcp(
      "127.0.0.1",
      0,
    )

    server.close

    server.wait_for_shutdown(Time::Span.zero).should be_true
  ensure
    server.close if server && !server.closed?
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end

  it "rejects shutdown waiting before close without stopping the server" do
    directory = File.tempname("fud-shutdown-precondition")
    Dir.mkdir(directory)
    server = FUD.server(directory)
    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    url = "http://#{address}/files/missing.png"

    HTTP::Client.get(url).status_code.should eq(404)

    expect_raises(ArgumentError, "Server must be closed first") do
      server.wait_for_shutdown(10.milliseconds)
    end

    server.closed?.should be_false
    HTTP::Client.get(url).status_code.should eq(404)
  ensure
    server.close if server && !server.closed?
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end

  it "bounds shutdown waiting and closes a stalled connection" do
    directory = File.tempname("fud-shutdown")
    Dir.mkdir(directory)
    server = FUD.server(directory)
    address = server.bind_tcp("127.0.0.1", 0)
    listen_finished = Channel(Nil).new(1)

    spawn do
      server.listen
    ensure
      listen_finished.send(nil)
    end

    socket = TCPSocket.new(
      address.address,
      address.port,
    )
    socket.read_timeout = 1.second
    socket << "GET /files/missing.png HTTP/1.1\r\nHost: localhost\r\n\r\n"
    socket.flush

    HTTP::Client::Response.from_io(socket).status_code.should eq(404)

    server.close
    listen_finished.receive
    server.wait_for_shutdown(10.milliseconds).should be_false
    socket.read_byte.should be_nil
    server.wait_for_shutdown(1.second).should be_true
  ensure
    socket.try(&.close)
    server.close if server && !server.closed?
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end

  it "serves existing files with their content type and length" do
    with_fud do |url|
      response = HTTP::Client.get("#{url}/files/sample.png")

      response.status_code.should eq(200)
      response.body.should eq("\x89PNG\r\n\x1a\n")
      response.headers["Content-Type"].should eq("image/png")
      response.headers["Content-Length"].should eq("8")
      response.headers["X-Content-Type-Options"].should eq("nosniff")
      response.headers["Content-Security-Policy"]?.should be_nil
      response.headers["Cache-Control"].should eq("public, max-age=0, must-revalidate")
    end
  end

  it "supports HEAD without sending a response body" do
    with_fud do |url|
      response = HTTP::Client.head("#{url}/files/sample.png")

      response.status_code.should eq(200)
      response.body.should be_empty
      response.headers["Cache-Control"].should eq("public, max-age=0, must-revalidate")
      response.headers["Content-Length"].should eq("8")
    end
  end

  it "allows inline media and serves other files as attachments for GET, HEAD and Range" do
    extensions = {
      ".jpg" => "inline", ".png" => "inline", ".gif" => "inline",
      ".webp" => "inline", ".avif" => "inline", ".bmp" => "inline", ".tiff" => "inline",
      ".mp3" => "inline", ".mp4" => "inline",
      ".html" => "attachment", ".svg" => "attachment", ".xml" => "attachment",
      ".js" => "attachment", ".pdf" => "attachment", ".zip" => "attachment",
      ".docx" => "attachment", ".txt" => "attachment", ".unknown" => "attachment",
    }

    extensions.each do |extension, disposition|
      with_fud do |url, directory|
        path = File.join(directory, "files", "disposition#{extension}")
        File.write(path, "file content")

        {
          {"GET", HTTP::Headers.new, 200},
          {"HEAD", HTTP::Headers.new, 200},
          {"GET", HTTP::Headers{"Range" => "bytes=0-2"}, 206},
        }.each do |method, headers, status|
          response = HTTP::Client.exec(
            method,
            "#{url}/files/disposition#{extension}",
            headers: headers,
          )

          response.status_code.should eq(status)
          response.headers["Content-Disposition"].should eq(disposition)
          response.headers["X-Content-Type-Options"].should eq("nosniff")
        end
      ensure
        File.delete?(path) if path
      end
    end
  end

  it "does not use operating system or registered MIME types for existing files" do
    with_fud do |url, directory|
      File.write(File.join(directory, "files", "archive.fud-unknown"), "zip content")
      MIME.register(".fud-unknown", "application/x-fud-test")

      {HTTP::Headers.new, HTTP::Headers{"Range" => "bytes=0-2"}}.each do |headers|
        response = HTTP::Client.get(
          "#{url}/files/archive.fud-unknown",
          headers: headers,
        )

        response.headers["Content-Type"].should eq("application/octet-stream")
      end
    ensure
      File.delete?(File.join(directory, "files", "archive.fud-unknown"))
    end
  ensure
    MIME.register(".fud-unknown", "application/octet-stream")
  end

  it "supports byte range downloads" do
    with_fud do |url|
      {
        {"bytes=1-3", "PNG", "bytes 1-3/8"},
        {"bytes=4-", "\r\n\x1a\n", "bytes 4-7/8"},
        {"bytes=-3", "\n\x1a\n", "bytes 5-7/8"},
      }.each do |range, body, content_range|
        response = HTTP::Client.get(
          "#{url}/files/sample.png",
          headers: HTTP::Headers{"Range" => range},
        )

        response.status_code.should eq(206)
        response.body.should eq(body)
        response.headers["Content-Range"].should eq(content_range)
      end
    end
  end

  it "keeps conditional downloads working" do
    with_fud do |url|
      first_response = HTTP::Client.get("#{url}/files/sample.png")
      {nil, "bytes=0-0,2-2"}.each do |range|
        headers = HTTP::Headers{"If-None-Match" => first_response.headers["ETag"]}
        headers["Range"] = range if range
        response = HTTP::Client.get("#{url}/files/sample.png", headers: headers)

        response.status_code.should eq(304)
        response.body.should be_empty
      end
    end
  end

  it "ignores Range on HEAD and returns the full file length without a body" do
    with_fud do |url|
      response = HTTP::Client.head(
        "#{url}/files/sample.png",
        headers: HTTP::Headers{"Range" => "bytes=1-3"},
      )

      response.status_code.should eq(200)
      response.headers["Content-Length"].should eq("8")
      response.body.should be_empty
    end
  end

  it "returns a range only when the If-Range date matches the file" do
    with_fud do |url|
      path = "#{url}/files/sample.png"
      first = HTTP::Client.head(path)
      fresh = HTTP::Headers{"Range" => "bytes=1-3", "If-Range" => first.headers["Last-Modified"]}
      response = HTTP::Client.get(path, headers: fresh)

      response.status_code.should eq(206)
      response.body.should eq("PNG")

      {
        "Thu, 01 Jan 1970 00:00:00 GMT",
        "Fri, 01 Jan 2100 00:00:00 GMT",
        first.headers["ETag"],
        %q("unknown-version"),
        "invalid-date",
      }.each do |validator|
        headers = HTTP::Headers{"Range" => "bytes=1-3", "If-Range" => validator}
        response = HTTP::Client.get(path, headers: headers)

        response.status_code.should eq(200)
        response.body.should eq("\x89PNG\r\n\x1a\n")
      end
    end
  end

  it "ignores multiple ranges and returns the complete file" do
    with_fud do |url|
      {
        "bytes=0-0,2-2",
        "bytes=" + (["0-0"] * 9).join(','),
        "bytes=99-,100-",
        "bytes=0-0,99-",
      }.each do |range|
        response = HTTP::Client.get(
          "#{url}/files/sample.png",
          headers: HTTP::Headers{"Range" => range},
        )

        response.status_code.should eq(200)
        response.body.should eq("\x89PNG\r\n\x1a\n")
        response.headers["Content-Length"].should eq("8")
        response.headers["Content-Type"].should eq("image/png")
        response.headers["Content-Range"]?.should be_nil
      end
    end
  end

  it "serves public files without restricting filenames or subdirectories" do
    with_fud do |url, directory|
      nested_directory = File.join(directory, "files", "nested")
      nested_path = File.join(nested_directory, ".截图 100%.png")
      Dir.mkdir(nested_directory)
      File.write(nested_path, "image")

      path = URI.encode_path("/files/nested/.截图 100%.png")
      response = HTTP::Client.get("#{url}#{path}")

      response.status_code.should eq(200)
      response.body.should eq("image")
    ensure
      File.delete(nested_path) if nested_path && File.exists?(nested_path)
      Dir.delete(nested_directory) if nested_directory && Dir.exists?(nested_directory)
    end
  end

  it "returns 404 unless the request identifies a public file" do
    with_fud do |url, directory|
      temporary_path = File.join(directory, "tmp", "pending.png")
      File.write(temporary_path, "pending")

      paths = {"/", "/files/", "/files/missing.png", "/private.txt", "/tmp/pending.png"}
      paths.each do |path|
        HTTP::Client.get("#{url}#{path}").status_code.should eq(404)
      end
    ensure
      File.delete(temporary_path) if temporary_path && File.exists?(temporary_path)
    end
  end

  it "rejects writes to download paths and malformed upload requests" do
    with_fud do |url|
      response = HTTP::Client.post("#{url}/files/sample.png", body: "replacement")

      response.status_code.should eq(405)
      response.headers["Allow"].should eq("GET, HEAD")
      HTTP::Client.post("#{url}/upload", body: "image").status_code.should eq(400)
    end
  end

  it "changes the URL prefix without changing storage directories" do
    with_fud(download_base_url: "https://files.example/images") do |url, directory|
      response = HTTP::Client.get("#{url}/images/sample.png")

      response.status_code.should eq(200)
      response.body.should eq("\x89PNG\r\n\x1a\n")
      HTTP::Client.get("#{url}/files/sample.png").status_code.should eq(404)
      File.exists?(File.join(directory, "files", "sample.png")).should be_true
      Dir.exists?(File.join(directory, "images")).should be_false
    end
  end

  it "serves the same public file with or without the download prefix" do
    with_fud do |url|
      {"/files/sample.png", "/sample.png"}.each do |path|
        response = HTTP::Client.get("#{url}#{path}")

        response.status_code.should eq(200)
        response.body.should eq("\x89PNG\r\n\x1a\n")
        response.headers["X-Content-Type-Options"].should eq("nosniff")

        head = HTTP::Client.head("#{url}#{path}")

        head.status_code.should eq(200)
        head.body.should be_empty
        head.headers["Content-Length"].should eq(response.body.bytesize.to_s)
      end
    end
  end

  it "derives the optional download prefix from the base URL" do
    {
      {nil, ""},
      {"", ""},
      {" ", ""},
      {"https://files.example", ""},
      {"https://files.example/", ""},
      {"https://files.example/files", "/files"},
      {" https://files.example/images/ ", "/images"},
      {"https://files.example/images/files", "/images/files"},
    }.each do |configured, expected|
      with_fud(download_base_url: configured) do |url|
        response = HTTP::Client.get("#{url}#{expected}/sample.png")

        response.status_code.should eq(200)
        response.body.should eq("\x89PNG\r\n\x1a\n")
      end
    end
  end

  it "serves root download URLs without exposing private storage or changing upload routing" do
    with_fud(download_base_url: nil) do |url, directory|
      private_path = File.join(directory, "tmp", "private.txt")
      File.write(private_path, "private")

      response = HTTP::Client.get("#{url}/sample.png")

      response.status_code.should eq(200)
      response.body.should eq("\x89PNG\r\n\x1a\n")

      head = HTTP::Client.head("#{url}/sample.png")

      head.status_code.should eq(200)
      head.body.should be_empty
      head.headers["Content-Length"].should eq(response.body.bytesize.to_s)

      {"/", "/files/sample.png", "/private.txt", "/tmp/private.txt"}.each do |path|
        HTTP::Client.get("#{url}#{path}").status_code.should eq(404)
      end

      HTTP::Client.get("#{url}/upload").status_code.should eq(405)
      HTTP::Client.post("#{url}/sample.png", body: "replacement").status_code.should eq(405)
    ensure
      File.delete?(private_path) if private_path
    end
  end

  it "creates a missing nested storage root on startup" do
    root = File.tempname("fud-missing")
    directory = File.join(
      root,
      "nested",
      "data",
    )
    server = FUD.server(directory)

    Dir.exists?(File.join(directory, "files")).should be_true
    Dir.exists?(File.join(directory, "tmp")).should be_true
  ensure
    server.try(&.close)
    FileUtils.rm_r(root) if root && Dir.exists?(root)
  end

  it "rejects a storage root occupied by a file" do
    directory = File.tempname("fud-storage-file")

    File.write(
      directory,
      "existing file",
    )

    expect_raises(File::Error) do
      FUD.server(directory)
    end
  ensure
    File.delete?(directory) if directory
  end

  it "creates public and private storage directories on startup" do
    directory = File.tempname("fud-empty")
    Dir.mkdir(directory)

    server = FUD.server(directory)

    Dir.exists?(File.join(directory, "files")).should be_true
    Dir.exists?(File.join(directory, "tmp")).should be_true
  ensure
    server.try(&.close)
    if directory && Dir.exists?(directory)
      {"files", "tmp"}.each { |name| Dir.delete(File.join(directory, name)) }
      Dir.delete(directory)
    end
  end
end

private def with_fud(*, download_base_url : String? = "https://files.example/files", &)
  directory = File.tempname("fud-spec")
  Dir.mkdir(directory)
  server = FUD.server(directory, download_base_url: download_base_url)
  files_directory = File.join(directory, "files")
  image_path = File.join(files_directory, "sample.png")
  File.write(image_path, "\x89PNG\r\n\x1a\n")
  private_path = File.join(directory, "private.txt")
  File.write(private_path, "private")

  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  Fiber.yield

  yield "http://#{address}", directory
ensure
  server.try(&.close)
  File.delete(image_path) if image_path && File.exists?(image_path)
  File.delete(private_path) if private_path && File.exists?(private_path)
  Dir.delete(files_directory) if files_directory && Dir.exists?(files_directory)
  if directory && Dir.exists?(directory)
    temporary_directory = File.join(directory, "tmp")
    Dir.delete(temporary_directory) if Dir.exists?(temporary_directory)
  end
  Dir.delete(directory) if directory && Dir.exists?(directory)
end
