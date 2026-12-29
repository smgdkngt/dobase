# frozen_string_literal: true

module Mails
  # The mail services the setup form fills in the servers for (mail_provider_controller.js).
  # Hosts and ports are the ones each service documents; SMTP goes over 587 with STARTTLS
  # everywhere (smtp_tls). Each needs an app password: their sign-in with a browser (OAuth)
  # is nothing Dobase does.
  module Provider
    ALL = {
      "gmail" => {
        name: "Gmail", domains: %w[gmail.com googlemail.com],
        imap_host: "imap.gmail.com", imap_port: 993, imap_ssl: true,
        smtp_host: "smtp.gmail.com", smtp_port: 587, smtp_tls: true, smtp_auth: "plain",
        app_password_url: "https://myaccount.google.com/apppasswords",
        hint: "Gmail wants an app password, which needs 2-Step Verification on your Google account."
      },
      "icloud" => {
        name: "iCloud", domains: %w[icloud.com me.com mac.com],
        imap_host: "imap.mail.me.com", imap_port: 993, imap_ssl: true,
        smtp_host: "smtp.mail.me.com", smtp_port: 587, smtp_tls: true, smtp_auth: "plain",
        app_password_url: "https://support.apple.com/en-us/102654",
        hint: "iCloud wants an app-specific password, made under Sign-In and Security at account.apple.com."
      },
      "fastmail" => {
        name: "Fastmail", domains: %w[fastmail.com fastmail.fm],
        imap_host: "imap.fastmail.com", imap_port: 993, imap_ssl: true,
        smtp_host: "smtp.fastmail.com", smtp_port: 587, smtp_tls: true, smtp_auth: "plain",
        app_password_url: "https://www.fastmail.help/hc/en-us/articles/360058752854-App-passwords",
        hint: "Fastmail wants an app password with IMAP and SMTP access. Basic plans can't use other mail programs."
      },
      "outlook" => {
        name: "Outlook", domains: %w[outlook.com hotmail.com live.com msn.com],
        imap_host: "outlook.office365.com", imap_port: 993, imap_ssl: true,
        smtp_host: "smtp-mail.outlook.com", smtp_port: 587, smtp_tls: true, smtp_auth: "login",
        app_password_url: "https://support.microsoft.com/en-us/office/pop-imap-and-smtp-settings-for-outlook-com-d088b986-291d-42b8-9564-9c414e2aa040",
        hint: "Microsoft turns most password logins down and asks for a sign-in Dobase can't do yet. An app password works where Microsoft still allows one."
      },
      "other" => { name: "Other" }
    }.freeze

    # Other mail services where anyone can have an address, by the name before the country
    # (yahoo.com, yahoo.co.uk) and in full. Two people there have nothing to do with each other.
    OPEN_NAMES = %w[yahoo ymail rocketmail hotmail live outlook gmx aol yandex].freeze
    OPEN_DOMAINS = %w[
      proton.me protonmail.com protonmail.ch pm.me tutanota.com tutanota.de tuta.com tuta.io tutamail.com
      passport.com mail.com email.com mail.ru bk.ru inbox.ru list.ru rambler.ru zoho.com zohomail.com zohomail.eu
      hey.com duck.com mailbox.org posteo.de posteo.net hushmail.com startmail.com runbox.com disroot.org riseup.net
      web.de freenet.de t-online.de arcor.de orange.fr wanadoo.fr free.fr laposte.net sfr.fr neuf.fr
      libero.it virgilio.it tiscali.it alice.it tin.it seznam.cz email.cz centrum.cz wp.pl o2.pl onet.pl interia.pl
      ziggo.nl kpnmail.nl kpnplanet.nl planet.nl hetnet.nl home.nl casema.nl chello.nl upcmail.nl quicknet.nl xs4all.nl
      telfort.nl tele2.nl zonnet.nl solcon.nl telenet.be skynet.be proximus.be
      btinternet.com sky.com virginmedia.com ntlworld.com talktalk.net
      comcast.net verizon.net att.net sbcglobal.net bellsouth.net cox.net charter.net
      uol.com.br bol.com.br terra.com.br ukr.net i.ua walla.co.il
      naver.com daum.net hanmail.net qq.com 163.com 126.com sina.com foxmail.com rediffmail.com
      docomo.ne.jp ezweb.ne.jp softbank.ne.jp
    ].to_set.merge(ALL.values.flat_map { |provider| provider[:domains].to_a }).freeze

    def self.open_to_anyone?(domain)
      domain = domain.to_s.downcase
      name, country = domain.split(".", 2)
      OPEN_DOMAINS.include?(domain) || (OPEN_NAMES.include?(name) && country.to_s.match?(/\A(com|net|[a-z]{2})(\.[a-z]{2})?\z/))
    end

    # What the form's script needs: the servers to fill in and where the app password is made
    def self.presets
      ALL.transform_values do |provider|
        provider.except(:name).merge(provider.slice(:hint).transform_values { |hint| Translation.translate(hint) })
      end
    end
  end
end
