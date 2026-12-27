# frozen_string_literal: true

# Some addresses are the secret themselves: a link to reset a password, an invitation, a
# shared file. Rails filters parameters out of its log, but writes the path as it was asked
# for ("Started GET", "Redirected to", "No route matches"). Here the secret is taken out of
# any text with such an address in it, and the rest stays: /s/[FILTERED]/download.
#
# Which parts of a path are secret comes from the routes: every parameter whose name is in
# filter_parameters, so a new route with a :token is covered by itself.
#
# In an initializer and not in app/, because the logger holds on to it across code reloads.
module SecretLinks
  FILTERED = ActiveSupport::ParameterFilter::FILTERED

  # A slash, also as it is inside an address that is in another one (/open?url=web%2Bdobase%3A%2F%2F...)
  SLASH = %r{(?:/|%2[Ff])}
  # The link that opens a page in the installed app, however a browser writes it (ProtocolLink takes them all)
  APP_LINK = /(?i:web(?:[+ ]|%2B|%20)dobase(?::|%3A))/
  # Where an address can begin in a text: the path by itself, after a host, in the page that
  # opens a link in the installed app (/app/...) or as the link that page makes
  START = %r{(?:(?:\A|[\s"'`(\[,<=>]|://[^/\s"'<>]*|%3[Aa]%2[Ff]%2[Ff][^%\s"'<>&]*|/app)#{SLASH}+|#{APP_LINK}#{SLASH}*|"path" => "(?:app/)*)}
  QUERY = /(?<before>[?&;](?<name>[^?&;=\s"']+)=)[^&;#\s"'<>]+/

  # Everything the app logs goes through its logger's formatter
  module LogFormatter
    def call(*)
      SecretLinks.filter(super)
    end
  end

  def self.keep_out_of(logger)
    logger.formatter.extend(LogFormatter)
  end

  def self.filter(text)
    return text unless Rails.application.initialized?

    text = text.scrub # an address can hold bytes that are no text, which a pattern refuses
    patterns.each { |pattern| text = text.gsub(pattern, FILTERED) }
    text.gsub(QUERY) { "#{$~[:before]}#{parameters.filter_param($~[:name], $~[0].delete_prefix($~[:before]))}" }
  end

  def self.parameters
    @parameters ||= ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
  end
  private_class_method :parameters

  def self.patterns
    @patterns ||= begin
      paths = Rails.application.routes.routes.map { |route| route.path.spec.to_s.delete("()") }.uniq
      paths.flat_map { |path| secrets_in(path) }.uniq.map { |before| pattern_after(before, paths) }
    end
  end
  private_class_method :patterns

  # What comes before each secret in a path: "/s/" for "/s/:token/download"
  def self.secrets_in(path)
    path.to_enum(:scan, /[:*](\w+)/).filter_map { $~.pre_match if parameters.filter_param($1, "value") != "value" }
  end
  private_class_method :secrets_in

  # The part of an address after `before`, unless another route has a word of its own
  # there: "new" in /passwords/new is no token
  def self.pattern_after(before, paths)
    words = paths.filter_map { |path| path.delete_prefix(before)[/\A[\w-]+/] if path.start_with?(before) }.uniq
    not_a_word = /(?!#{Regexp.union(words)}(?:[\/.?#\s"'<>]|\z))/ if words.any?
    leading = before.delete_prefix("/").split(/[:*]\w+/, -1).map { |part| Regexp.escape(part).gsub("/", "#{SLASH}+") }.join("[^/\\s]+")

    %r{#{START}#{leading}\K#{not_a_word}[^/?#&\s"'<>]+}
  end
  private_class_method :pattern_after
end

# Not in development, where nothing is anyone's secret and the link in a mail is there to be copied
unless Rails.env.development?
  Rails.logger.broadcasts.each { |logger| SecretLinks.keep_out_of(logger) }
end
