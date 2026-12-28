require "./spec_helper"
require "file_utils"

private class FailingUploadNextHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    raise ArgumentError.new("Downstream error")
  end
end

private def with_upload_handler(*, max_size = 1024_i64, public_base_url : String? = nil, url_prefix : String = "/files", &)
  directory = File.tempname("fud-http-upload")
  Dir.mkdir(directory)
  server = FUD.server(directory, public_base_url: public_base_url, max_upload_size: max_size, url_prefix: url_prefix)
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
  {"images", "/images/", " images/ ", "", " ", "/", "///"}.each do |prefix|
    it "uses normalized prefix #{prefix.inspect} for upload results and downloads" do
      with_upload_handler(url_prefix: prefix) do |url|
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body(content))
        response.status_code.should eq(201)
        path = JSON.parse(response.body)["url"].as_s
        path.should start_with(prefix.strip.strip('/').empty? ? "/files/" : "/images/")
        path.should_not start_with("//")
        HTTP::Client.get("#{url}#{path}").body.should eq(content)
      end
    end
  end

  it "does not turn downstream handler errors into upload errors" do
    handler = FUD::UploadHandler.new(".", url_prefix: "/files", max_size: 1024_i64)
    handler.next = FailingUploadNextHandler.new
    context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/other"), HTTP::Server::Response.new(IO::Memory.new))

    expect_raises(ArgumentError, "Downstream error") do
      handler.call(context)
    end
  end

  {nil, "", " ", "https://files.example/", " https://files.example/ "}.each do |base_url|
    it "publishes an uploaded file with public base URL #{base_url.inspect}" do
      with_upload_handler(public_base_url: base_url) do |url|
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body(content))
        response.status_code.should eq(201)
        result = JSON.parse(response.body)
        result["url"].as_s.should start_with("#{base_url.try(&.strip.rstrip('/'))}/files/")
        result["size"].as_i.should eq(content.bytesize)
        result["mime_type"].as_s.should eq("image/png")
        path = URI.parse(result["url"].as_s).path
        HTTP::Client.get("#{url}#{path}").body.should eq(content)
      end
    end
  end

  it "keeps the first file and ignores subsequent files and fields" do
    with_upload_handler(max_size: 12_i64) do |url, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      body = upload_body(content).sub("--fud-boundary--\r\n", "")
      body += upload_body("x" * 13)
      body = body.sub("--fud-boundary--\r\n", "") + upload_body("ignored", field: "other")

      response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: body)
      response.status_code.should eq(201)
      response.headers["Connection"].should eq("close")
      result = JSON.parse(response.body)
      result["size"].as_i.should eq(content.bytesize)
      HTTP::Client.get("#{url}#{result["url"].as_s}").body.should eq(content)
      Dir.glob(File.join(directory, "files", "**", "*")).count { |path| File.file?(path) }.should eq(1)
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "returns success without reading the remaining file bodies" do
    with_upload_handler do |_, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      body = upload_body(content).sub("--fud-boundary--\r\n", "") + upload_body("x" * (128 * 1024))
      source = IO::Memory.new(body)
      request = HTTP::Request.new("POST", "/upload", headers: upload_headers, body: source)
      output = IO::Memory.new
      context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(output))
      handler = FUD::UploadHandler.new(directory, url_prefix: "/files", max_size: 1024_i64)

      handler.call(context)
      context.response.close

      context.response.status_code.should eq(201)
      context.response.headers["Connection"].should eq("close")
      source.pos.should be < body.bytesize
      output.to_s.should contain(%("mime_type":"image/png"))
      files = Dir.glob(File.join(directory, "files", "**", "*.png"))
      files.size.should eq(1)
      File.read(files.first).should eq(content)
    end
  end

  it "rejects wrong methods, missing fields, unsupported types and oversized files" do
    with_upload_handler(max_size: 12_i64) do |url, directory|
      HTTP::Client.get("#{url}/upload").status_code.should eq(405)
      HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body("text")).status_code.should eq(415)
      HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body("x" * 13)).status_code.should eq(413)
      HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body("text", field: "other")).status_code.should eq(400)
      Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end
  it "removes the first file if its closing boundary is malformed" do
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

  it "bounds request bytes without relying on Content-Length" do
    source = IO::Memory.new("x" * 100)
    limited = FUD::LimitedBody.new(source, 10_i64)
    expect_raises(FUD::SavedFile::TooLargeError) { limited.gets_to_end }
    source.pos.should eq(11)
    expect_raises(FUD::SavedFile::TooLargeError) { limited.gets_to_end }
    source.pos.should eq(11)
  end

  it "rejects oversized chunked requests and excessive multipart headers" do
    with_upload_handler do |url, directory|
      body = "x" * (140 * 1024)
      response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: IO::Memory.new(body))
      response.status_code.should eq(413)
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end
end
