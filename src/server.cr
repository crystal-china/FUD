require "./image_server"

directory = ENV.fetch("STORAGE_DIR", "./data")
url_prefix = ENV.fetch("URL_PREFIX", "/files").rstrip('/')
host = ENV.fetch("HOST", "127.0.0.1")
port = ENV.fetch("PORT", "8080").to_i

server = ImageServer.server(directory, url_prefix: url_prefix)
address = server.bind_tcp(host, port)

Signal::INT.trap { server.close }
Signal::TERM.trap { server.close }

puts "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address}#{URI.encode_path(url_prefix)}/"
server.listen
