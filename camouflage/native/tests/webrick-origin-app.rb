# Test application. WEBrick serves the document root and generates its own errors.
require 'webrick'

class State < WEBrick::HTTPServlet::AbstractServlet
  def initialize(server, state_path, password)
    super(server)
    @state_path = state_path
    @password = password
  end

  def service(request, response)
    WEBrick::HTTPAuth.basic_auth(request, response, 'state') do |user, password|
      user == 'operator' && password == @password
    end
    super
  end

  def do_GET(_request, response)
    response['Content-Type'] = 'application/octet-stream'
    response.body = File.binread(@state_path)
  end

  def do_PUT(request, response)
    File.binwrite(@state_path, request.body)
    response.status = 204
  end
end

work, port = ARGV
server = WEBrick::HTTPServer.new(BindAddress: '127.0.0.1', Port: Integer(port),
                                 DocumentRoot: File.join(work, 'www'))
server.mount('/state', State, File.join(work, 'state.bin'), ENV.fetch('TEST_PASSWORD'))
trap('TERM') { server.shutdown }
server.start
