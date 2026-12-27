require "./spec_helper"

describe FUD do
  it "bounds shutdown waiting and closes a stalled connection" do
    directory = File.tempname("fud-shutdown")
    Dir.mkdir(directory)
    server = FUD.server(directory)
    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    socket = TCPSocket.new(address.address, address.port)
    deadline = Time.instant + 1.second
    while server.active_connections == 0 && Time.instant < deadline
      Fiber.yield
    end
    server.active_connections.should eq(1)
    server.close
    server.wait_for_shutdown(10.milliseconds).should be_false
    server.active_connections.should eq(0)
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

  it "supports byte range downloads" do
    with_fud do |url|
      headers = HTTP::Headers{"Range" => "bytes=1-3"}
      response = HTTP::Client.get("#{url}/files/sample.png", headers: headers)

      response.status_code.should eq(206)
      response.body.should eq("PNG")
      response.headers["Content-Range"].should eq("bytes 1-3/8")
    end
  end

  it "keeps conditional downloads working" do
    with_fud do |url|
      first_response = HTTP::Client.get("#{url}/files/sample.png")
      headers = HTTP::Headers{"If-None-Match" => first_response.headers["ETag"]}
      response = HTTP::Client.get("#{url}/files/sample.png", headers: headers)

      response.status_code.should eq(304)
      response.body.should be_empty
    end
  end

  it "honors If-Range dates, ignores weak validators and bounds multiple ranges" do
    with_fud do |url|
      path = "#{url}/files/sample.png"
      first = HTTP::Client.head(path)
      fresh = HTTP::Headers{"Range" => "bytes=1-3", "If-Range" => first.headers["Last-Modified"]}
      HTTP::Client.get(path, headers: fresh).status_code.should eq(206)
      stale = HTTP::Headers{"Range" => "bytes=1-3", "If-Range" => "Thu, 01 Jan 1970 00:00:00 GMT"}
      HTTP::Client.get(path, headers: stale).status_code.should eq(200)
      weak = HTTP::Headers{"Range" => "bytes=1-3", "If-Range" => first.headers["ETag"]}
      HTTP::Client.get(path, headers: weak).status_code.should eq(200)
      many = HTTP::Headers{"Range" => "bytes=" + (["0-0"] * 9).join(',')}
      HTTP::Client.get(path, headers: many).status_code.should eq(416)
      head = HTTP::Client.head(path, headers: HTTP::Headers{"Range" => "bytes=1-3"})
      head.status_code.should eq(200)
      head.headers["Content-Length"].should eq("8")
      head.body.should be_empty
      HTTP::Client.get(path, headers: HTTP::Headers{"Range" => "bytes=99-"}).status_code.should eq(416)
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
      other_directory = File.join(directory, "files-backup")
      other_path = File.join(other_directory, "sample.png")
      Dir.mkdir(other_directory)
      File.write(temporary_path, "pending")
      File.write(other_path, "backup")

      paths = {"/", "/files/", "/files/missing.png", "/private.txt", "/tmp/pending.png",
               "/files-backup/sample.png", "/files/../private.txt", "/files/%2e%2e/private.txt"}
      paths.each do |path|
        HTTP::Client.get("#{url}#{path}").status_code.should eq(404)
      end
    ensure
      File.delete(temporary_path) if temporary_path && File.exists?(temporary_path)
      File.delete(other_path) if other_path && File.exists?(other_path)
      Dir.delete(other_directory) if other_directory && Dir.exists?(other_directory)
    end
  end

  it "rejects uploads and other unsupported methods" do
    with_fud do |url|
      response = HTTP::Client.post("#{url}/files/sample.png", body: "replacement")

      response.status_code.should eq(405)
      response.headers["Allow"].should eq("GET, HEAD")
      HTTP::Client.post("#{url}/upload", body: "image").status_code.should eq(404)
    end
  end

  it "changes the URL prefix without changing storage directories" do
    with_fud(url_prefix: "/images") do |url, directory|
      response = HTTP::Client.get("#{url}/images/sample.png")

      response.status_code.should eq(200)
      response.body.should eq("\x89PNG\r\n\x1a\n")
      {"/files/sample.png", "/images-backup/sample.png", "/images/../private.txt"}.each do |path|
        HTTP::Client.get("#{url}#{path}").status_code.should eq(404)
      end
      File.exists?(File.join(directory, "files", "sample.png")).should be_true
      Dir.exists?(File.join(directory, "images")).should be_false
    end
  end

  it "rejects a nonexistent storage directory" do
    expect_raises(ArgumentError, "Storage directory does not exist") do
      FUD.server(File.tempname("fud-missing"))
    end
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

private def with_fud(*, url_prefix : String = "/files", &)
  directory = File.tempname("fud-spec")
  Dir.mkdir(directory)
  server = FUD.server(directory, url_prefix: url_prefix)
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
