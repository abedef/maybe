# Start time and memory of the Rails processes, run by ../run.py inside the reference container.
#
#   ruby blood-trial/bench/rails/process.rb RUNS
#
# Plain Ruby: it starts the app's own programs as children, one at a time. Puma listens on a port of
# this container only, which nothing publishes. `ready` is the first answer to GET /up, or for
# Sidekiq its first heartbeat in Redis, from the moment the command was started. Memory is the sum
# over the process and its children of PSS (shared pages divided among their users), after a second
# without work.
require "json"
require "net/http"
require "socket"

STDOUT.sync = true
PORT = 39_517
NS = 1_000_000_000

def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)

def family_of(pid)
  parents = Dir.glob("/proc/[0-9]*/stat").filter_map { |f| File.read(f).then { |s| [ s.to_i, s[/\) \S (\d+)/, 1].to_i ] } rescue nil }
  found = [ pid ]
  found.each { |p| parents.each { |child, parent| found << child if parent == p } }
  found
end

def memory_kb(pid) = family_of(pid).sum { |p| File.read("/proc/#{p}/smaps_rollup")[/^Pss:\s+(\d+)/, 1].to_i rescue 0 }

def up?
  Net::HTTP.start("127.0.0.1", PORT, open_timeout: 1, read_timeout: 30) { |h| h.get("/up", "X-Forwarded-Proto" => "https").code == "200" }
rescue SystemCallError, IOError, Net::OpenTimeout
  false
end

def redis(command)
  host, port = ENV.fetch("REDIS_URL")[%r{//([^/]+)}, 1].split(":")
  TCPSocket.open(host, port.to_i) do |s|
    s.write("SELECT #{ENV.fetch("REDIS_URL")[/\d+\z/]}\r\n#{command}\r\n")
    s.gets
    s.gets.to_s
  end
end

def started(name, command, env = {})
  from = clock
  pid = Process.spawn(env, *command, out: "/tmp/#{name}.log", err: "/tmp/#{name}.log")
  until yield
    abort "#{name} ended:\n#{File.read("/tmp/#{name}.log").lines.last(20).join}" if Process.waitpid(pid, Process::WNOHANG)
    abort "#{name} was not ready after 5 minutes" if clock - from > 300 * NS
    sleep 0.02
  end
  ready = clock - from
  sleep 1
  kb = memory_kb(pid)
  Process.kill("TERM", pid)
  Process.wait(pid)
  puts({ bench: 1, side: "rails", process: name, ready_ns: ready, memory_kb: kb }.to_json)
end

ARGV[0].to_i.times do
  from = clock
  kb = IO.popen([ "bin/rails", "runner", 'puts File.read("/proc/self/smaps_rollup")[/^Pss:\s+(\d+)/, 1]' ], &:read).to_i
  puts({ bench: 1, side: "rails", process: "runner", ready_ns: clock - from, memory_kb: kb }.to_json)
  started("puma", %w[bundle exec puma -C config/puma.rb], "PORT" => PORT.to_s) { up? }
  redis("DEL processes")
  started("sidekiq", %w[bundle exec sidekiq]) { redis("SCARD processes").start_with?(":1") }
end
