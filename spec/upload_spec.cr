require "./spec_helper"

private class UploadSource < IO
  getter read_count = 0
  getter largest_read = 0

  def initialize(@io : IO, @fail_after : Int32? = nil)
  end

  def read(slice : Bytes) : Int32
    @read_count += 1
    if (fail_after = @fail_after) && read_count > fail_after
      raise IO::Error.new("Interrupted upload")
    end

    @largest_read = Math.max(largest_read, slice.size)
    @io.read(slice[0, Math.min(slice.size, 4093)])
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only source")
  end
end

private PNG_HEADER = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"

describe ImageServer::Upload do
  it "streams a non-seekable source and returns a saved file without losing its header" do
    with_upload_directory do |directory|
      content = PNG_HEADER + "x" * (128 * 1024)
      input = IO::Memory.new("skip" + content)
      input.skip(4)
      source = UploadSource.new(input)

      upload = ImageServer::Upload.save(source, directory: directory, max_size: 256 * 1024)

      File.dirname(upload.path).should eq(File.join(directory, "files"))
      File.extname(upload.path).should eq(".png")
      upload.size.should eq(content.bytesize)
      upload.mime_type.should eq("image/png")
      File.read(upload.path).should eq(content)
      source.read_count.should be > 1
      source.largest_read.should be <= IO::DEFAULT_BUFFER_SIZE
      input.closed?.should be_false
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "stores each supported format unchanged with a detected extension" do
    with_upload_directory do |directory|
      {
        {"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01", ".jpg", "image/jpeg"},
        {PNG_HEADER, ".png", "image/png"},
        {"GIF89a\x01\x00\x01\x00\x00\x00", ".gif", "image/gif"},
        {"RIFF\x16\x00\x00\x00WEBP", ".webp", "image/webp"},
        {"\x00\x00\x00\x10ftypavif", ".avif", "image/avif"},
        {"BM" + "\x00" * 10, ".bmp", "image/bmp"},
        {"II\x2a\x00" + "\x00" * 8, ".tiff", "image/tiff"},
      }.each do |content, extension, mime_type|
        upload = ImageServer::Upload.save(IO::Memory.new(content), directory: directory, max_size: 1024)

        File.extname(upload.path).should eq(extension)
        upload.mime_type.should eq(mime_type)
        File.read(upload.path).should eq(content)
      end
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "accepts the size boundary and rejects excess actual bytes without publishing" do
    with_upload_directory do |directory|
      ImageServer::Upload.save(IO::Memory.new(PNG_HEADER), directory: directory, max_size: PNG_HEADER.bytesize)
      source = IO::Memory.new(PNG_HEADER + "x" * 1024)

      expect_raises(ImageServer::Upload::TooLargeError) do
        ImageServer::Upload.save(source, directory: directory, max_size: PNG_HEADER.bytesize)
      end

      source.pos.should eq(PNG_HEADER.bytesize + 1)
      source.closed?.should be_false
      Dir.children(File.join(directory, "files")).size.should eq(1)
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "removes partial files after read failures and rejects empty, unknown or SVG content" do
    with_upload_directory do |directory|
      source = UploadSource.new(IO::Memory.new("x" * 8192), fail_after: 1)
      expect_raises(IO::Error, "Interrupted upload") do
        ImageServer::Upload.save(source, directory: directory, max_size: 16384)
      end

      {"", "not an image", "<svg/>"}.each do |content|
        expect_raises(ImageServer::Upload::UnsupportedTypeError) do
          ImageServer::Upload.save(IO::Memory.new(content), directory: directory, max_size: 1024)
        end
      end

      Dir.children(File.join(directory, "files")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "does not overwrite an existing public filename" do
    with_upload_directory do |directory|
      reader, writer = IO.pipe
      spawn do
        name = "#{Dir.children(File.join(directory, "tmp")).first}.png"
        File.write(File.join(directory, "files", name), "existing")
        writer << PNG_HEADER
      ensure
        writer.close
      end

      expect_raises(File::AlreadyExistsError) do
        ImageServer::Upload.save(reader, directory: directory, max_size: 1024)
      end

      files = Dir.children(File.join(directory, "files"))
      files.size.should eq(1)
      File.read(File.join(directory, "files", files.first)).should eq("existing")
      Dir.children(File.join(directory, "tmp")).should be_empty
    ensure
      reader.try(&.close)
      writer.try(&.close)
    end
  end

  it "cleans up when publication fails and rejects invalid limits before reading" do
    with_upload_directory do |directory|
      source = IO::Memory.new(PNG_HEADER)
      expect_raises(ArgumentError, "Maximum upload size must be positive") do
        ImageServer::Upload.save(source, directory: directory, max_size: 0)
      end
      source.pos.should eq(0)

      Dir.delete(File.join(directory, "files"))
      expect_raises(File::NotFoundError) do
        ImageServer::Upload.save(source, directory: directory, max_size: 1024)
      end
      source.closed?.should be_false
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end
end

private def with_upload_directory(&)
  directory = File.tempname("image-server-upload-spec")
  {"tmp", "files"}.each { |name| Dir.mkdir_p(File.join(directory, name)) }

  yield directory
ensure
  if directory && Dir.exists?(directory)
    {"tmp", "files"}.each do |name|
      path = File.join(directory, name)
      next unless Dir.exists?(path)

      Dir.children(path).each { |child| File.delete(File.join(path, child)) }
      Dir.delete(path)
    end
    Dir.delete(directory)
  end
end
