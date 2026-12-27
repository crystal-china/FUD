require "./spec_helper"
require "file_utils"

private def with_upload_handler(*, max_size = 1024_i64, &)
  directory = File.tempname("fud-http-upload")
  Dir.mkdir(directory)
  server = FUD.server(directory, public_base_url: "https://files.example", max_upload_size: max_size)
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
  it "publishes an uploaded file and returns its configured URL rather than Host" do
    with_upload_handler do |url|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: upload_body(content))
      response.status_code.should eq(201)
      result = JSON.parse(response.body)
      result["url"].as_s.should start_with("https://files.example/files/")
      result["size"].as_i.should eq(content.bytesize)
      result["mime_type"].as_s.should eq("image/png")
      path = URI.parse(result["url"].as_s).path
      HTTP::Client.get("#{url}#{path}").body.should eq(content)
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

  it "removes the first file if a second field or malformed closing boundary rejects the request" do
    with_upload_handler do |url, directory|
      content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"
      first = upload_body(content)
      second = first.sub("--fud-boundary--\r\n", "--fud-boundary\r\nContent-Disposition: form-data; name=\"other\"\r\n\r\ntext\r\n--fud-boundary--\r\n")
      {second, first.sub("--fud-boundary--\r\n", "--fud-boundary")}.each do |body|
        response = HTTP::Client.post("#{url}/upload", headers: upload_headers, body: body)
        response.status_code.should eq(400)
        Dir.glob(File.join(directory, "files", "**", "*.png")).should be_empty
        Dir.children(File.join(directory, "tmp")).should be_empty
      end
    end
  end

  it "bounds request bytes without relying on Content-Length" do
    source = IO::Memory.new("x" * 100)
    limited = FUD::LimitedBody.new(source, 10_i64)
    expect_raises(FUD::Upload::TooLargeError) { limited.gets_to_end }
    source.pos.should eq(11)
    expect_raises(FUD::Upload::TooLargeError) { limited.gets_to_end }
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
