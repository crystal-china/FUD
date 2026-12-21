require "./image_server"

directory = ENV.fetch("STORAGE_DIR", "./data")
host = ENV.fetch("HOST", "127.0.0.1")
port = ENV.fetch("PORT", "8080").to_i

server = ImageServer.server(directory)
address = server.bind_tcp(host, port)

Signal::INT.trap { server.close }
Signal::TERM.trap { server.close }

puts "Serving #{File.expand_path(directory)} at http://#{address}"
server.listen
