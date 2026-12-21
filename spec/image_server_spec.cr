require "./spec_helper"

describe ImageServer do
  it "serves existing files with their content type and length" do
    with_image_server do |url|
      response = HTTP::Client.get("#{url}/files/sample.png")

      response.status_code.should eq(200)
      response.body.should eq("\x89PNG\r\n\x1a\n")
      response.headers["Content-Type"].should eq("image/png")
      response.headers["Content-Length"].should eq("8")
    end
  end

  it "supports HEAD without sending a response body" do
    with_image_server do |url|
      response = HTTP::Client.head("#{url}/files/sample.png")

      response.status_code.should eq(200)
      response.body.should be_empty
      response.headers["Content-Length"].should eq("8")
    end
  end

  it "returns 404 for missing files" do
    with_image_server do |url|
      HTTP::Client.get("#{url}/files/missing.png").status_code.should eq(404)
    end
  end

  it "supports byte range downloads" do
    with_image_server do |url|
      headers = HTTP::Headers{"Range" => "bytes=1-3"}
      response = HTTP::Client.get("#{url}/files/sample.png", headers: headers)

      response.status_code.should eq(206)
      response.body.should eq("PNG")
      response.headers["Content-Range"].should eq("bytes 1-3/8")
    end
  end

  it "keeps conditional downloads working" do
    with_image_server do |url|
      first_response = HTTP::Client.get("#{url}/files/sample.png")
      headers = HTTP::Headers{"If-None-Match" => first_response.headers["ETag"]}
      response = HTTP::Client.get("#{url}/files/sample.png", headers: headers)

      response.status_code.should eq(304)
      response.body.should be_empty
    end
  end

  it "returns 404 for directory and unknown routes" do
    with_image_server do |url|
      ["/", "/files", "/files/", "/unknown"].each do |path|
        HTTP::Client.get("#{url}#{path}").status_code.should eq(404)
      end
    end
  end

  it "does not expose files outside the public files directory" do
    with_image_server do |url|
      HTTP::Client.get("#{url}/private.txt").status_code.should eq(404)
    end
  end

  it "does not provide an upload route on the download server" do
    with_image_server do |url|
      HTTP::Client.post("#{url}/upload", body: "image").status_code.should eq(404)
    end
  end

  it "rejects uploads and other unsupported methods" do
    with_image_server do |url|
      response = HTTP::Client.post("#{url}/files/sample.png", body: "replacement")

      response.status_code.should eq(405)
      response.headers["Allow"].should eq("GET, HEAD")
      HTTP::Client.get("#{url}/files/sample.png").body.should eq("\x89PNG\r\n\x1a\n")
    end
  end

  it "rejects a nonexistent storage directory" do
    expect_raises(ArgumentError, "Image directory does not exist") do
      ImageServer.server(File.tempname("image-server-missing"))
    end
  end
end

private def with_image_server(&)
  directory = File.tempname("image-server-spec")
  Dir.mkdir(directory)
  files_directory = File.join(directory, "files")
  Dir.mkdir(files_directory)
  image_path = File.join(files_directory, "sample.png")
  File.write(image_path, "\x89PNG\r\n\x1a\n")
  private_path = File.join(directory, "private.txt")
  File.write(private_path, "private")

  server = ImageServer.server(directory)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }

  yield "http://#{address}"
ensure
  server.try(&.close)
  File.delete(image_path) if image_path && File.exists?(image_path)
  File.delete(private_path) if private_path && File.exists?(private_path)
  Dir.delete(files_directory) if files_directory && Dir.exists?(files_directory)
  Dir.delete(directory) if directory && Dir.exists?(directory)
end
