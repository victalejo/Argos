#!/usr/bin/env ruby
# Reparte a los probadores externos de TestFlight el build que acaban de subir upload-ios.sh o
# upload-mac.sh. Espera a que App Store Connect lo procese, le pone «Qué probar» (la sección de
# la versión en CHANGELOG.md), lo añade al grupo externo y lo envía a la revisión beta de Apple.
# Apple revisa una vez por versión: con la versión ya aprobada, el build llega enseguida.
# Idempotente: lo que ya está hecho no se repite.
#
# Uso: ruby scripts/appstore/distribute-beta.rb IOS|MAC_OS [build]
#      ASC_BETA_GROUP cambia el grupo (por defecto «Probadores»).
require "openssl"
require "json"
require "net/http"
require "base64"

KEY_ID = ENV.fetch("ASC_KEY_ID", "2UBA4WQ5B5")
ISSUER = ENV.fetch("ASC_ISSUER_ID", "0cfaa54f-c1ad-4ebd-84f8-c6b6c5530a1e")
KEY = OpenSSL::PKey::EC.new(File.read(File.expand_path("~/.appstoreconnect/private_keys/AuthKey_#{KEY_ID}.p8")))
APP_ID = "6831410935"
PLATFORM = ARGV[0].to_s
abort "Uso: ruby scripts/appstore/distribute-beta.rb IOS|MAC_OS [build]" unless %w[IOS MAC_OS].include?(PLATFORM)
ROOT = File.expand_path("../..", __dir__)
PROJECT = File.read(File.join(ROOT, "project.yml"))
VERSION = PROJECT[/MARKETING_VERSION: "([^"]+)"/, 1]
BUILD = ARGV[1] || PROJECT[/CURRENT_PROJECT_VERSION: "([^"]+)"/, 1]
GROUP = ENV.fetch("ASC_BETA_GROUP", "Probadores")
WAIT_MINUTES = 40

def b64(s); Base64.urlsafe_encode64(s, padding: false); end

def token
  now = Time.now.to_i
  input = "#{b64({ alg: 'ES256', kid: KEY_ID, typ: 'JWT' }.to_json)}.#{b64({ iss: ISSUER, iat: now, exp: now + 900, aud: 'appstoreconnect-v1' }.to_json)}"
  asn = OpenSSL::ASN1.decode(KEY.sign(OpenSSL::Digest::SHA256.new, input))
  "#{input}.#{b64(asn.value.map { |i| i.value.to_s(2).rjust(32, "\x00")[-32..-1] }.join)}"
end

def api(method, path, body = nil)
  uri = URI("https://api.appstoreconnect.apple.com#{path}")
  req = Net::HTTP.const_get(method.capitalize).new(uri)
  req["Authorization"] = "Bearer #{token}"
  req["Content-Type"] = "application/json"
  req.body = body.to_json if body
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
  data = res.body.to_s.empty? ? {} : JSON.parse(res.body)
  abort "✘ #{method} #{path} → #{res.code}: #{data['errors']&.map { |e| e['detail'] }&.join('; ')}" unless res.code.start_with?("2")
  data
end

# La sección de la versión en CHANGELOG.md, en texto plano (máximo de Apple: 4000 caracteres).
def changelog_notes
  text = File.read(File.join(ROOT, "CHANGELOG.md"))
  section = text[/^## \[#{Regexp.escape(VERSION)}\][^\n]*\n(.*?)(?=^## \[|\z)/m, 1]
  return nil if section.nil? || section.strip.empty?
  plain = section.gsub("**", "").gsub(/`([^`]*)`/, '\1').gsub(/^### /, "").gsub(/^- /, "• ").strip
  plain.length > 4000 ? "#{plain[0, 3990]}…" : plain
end

# 1. El build, ya procesado.
build = nil
deadline = Time.now + WAIT_MINUTES * 60
loop do
  query = "filter[app]=#{APP_ID}&filter[version]=#{BUILD}&filter[preReleaseVersion.version]=#{VERSION}" \
          "&filter[preReleaseVersion.platform]=#{PLATFORM}&limit=1"
  found = api("GET", "/v1/builds?#{query}")["data"].first
  state = found&.dig("attributes", "processingState")
  if state == "VALID"
    build = found
    break
  end
  abort "✘ El build #{BUILD} (#{PLATFORM}) quedó #{state}" if %w[FAILED INVALID].include?(state)
  abort "✘ El build #{BUILD} (#{PLATFORM}) no terminó de procesarse en #{WAIT_MINUTES} min: vuelve a lanzar este script más tarde" if Time.now > deadline
  puts "… build #{BUILD} (#{PLATFORM}): #{state || 'aún no aparece'}"
  sleep 30
end
puts "✔ Build #{BUILD} (#{PLATFORM} #{VERSION}) procesado"

# 2. «Qué probar».
if (notes = changelog_notes)
  locs = api("GET", "/v1/builds/#{build['id']}/betaBuildLocalizations")["data"]
  if locs.empty?
    api("POST", "/v1/betaBuildLocalizations", { data: { type: "betaBuildLocalizations", attributes: { locale: "es-MX", whatsNew: notes },
                                                         relationships: { build: { data: { type: "builds", id: build["id"] } } } } })
  else
    locs.each do |loc|
      next if loc["attributes"]["whatsNew"] == notes
      api("PATCH", "/v1/betaBuildLocalizations/#{loc['id']}", { data: { type: "betaBuildLocalizations", id: loc["id"], attributes: { whatsNew: notes } } })
    end
  end
  puts "✔ «Qué probar» desde CHANGELOG.md (#{VERSION})"
else
  puts "· CHANGELOG.md no tiene sección [#{VERSION}]: el build va sin «Qué probar»"
end

# 3. Al grupo externo.
group = api("GET", "/v1/apps/#{APP_ID}/betaGroups?limit=50")["data"].find { |g| g["attributes"]["name"] == GROUP }
abort "✘ No existe el grupo de TestFlight «#{GROUP}»" unless group
abort "✘ «#{GROUP}» es un grupo interno: los internos ya reciben todos los builds" if group["attributes"]["isInternalGroup"]
in_group = api("GET", "/v1/betaGroups/#{group['id']}/builds?limit=200")["data"].any? { |b| b["id"] == build["id"] }
api("POST", "/v1/betaGroups/#{group['id']}/relationships/builds", { data: [{ type: "builds", id: build["id"] }] }) unless in_group
puts "✔ En el grupo «#{GROUP}»"

# 4. Revisión beta de Apple.
submitted = api("GET", "/v1/betaAppReviewSubmissions?filter[build]=#{build['id']}")["data"].first
submitted ||= api("POST", "/v1/betaAppReviewSubmissions", { data: { type: "betaAppReviewSubmissions",
                                                                     relationships: { build: { data: { type: "builds", id: build["id"] } } } } })["data"]
puts "✔ Revisión beta: #{submitted.dig('attributes', 'betaReviewState')}"
