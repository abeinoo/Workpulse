# frozen_string_literal: true

require "rails_helper"

RSpec.describe BrandingHelper, type: :helper do
  let(:public_dir) { Rails.root.join("public") }
  let(:version) { BrandingHelper::ASSET_VERSION }

  def public_file(url)
    public_dir.join(URI.parse(url).path.delete_prefix("/"))
  end

  describe "#brand_icon_path" do
    it "defaults to the SVG app icon with the cache-busting version" do
      expect(helper.brand_icon_path).to eq("/icon.svg?v=#{version}")
    end

    it "points every variant at a file that exists in public/" do
      BrandingHelper::BRAND_ICONS.each_key do |variant|
        expect(public_file(helper.brand_icon_path(variant))).to exist, "missing file for #{variant}"
      end
    end

    it "raises on an unknown variant" do
      expect { helper.brand_icon_path(:nope) }.to raise_error(KeyError)
    end
  end

  describe "#brand_wordmark" do
    def words(html)
      Nokogiri::HTML.fragment(html).css("span").map { |s| [ s.text, s["class"] ] }
    end

    it "renders Work Pulse in English, work word first" do
      I18n.with_locale(:en) do
        html = helper.brand_wordmark(work_class: "w", pulse_class: "p")
        expect(html).to be_html_safe
        expect(Nokogiri::HTML.fragment(html).text).to eq("Work Pulse")
        expect(words(html)).to eq([ [ "Work", "w" ], [ "Pulse", "p" ] ])
      end
    end

    it "renders نبض العمل in Arabic, keeping each word's colour class" do
      I18n.with_locale(:ar) do
        html = helper.brand_wordmark(work_class: "w", pulse_class: "p")
        expect(Nokogiri::HTML.fragment(html).text).to eq("نبض العمل")
        expect(words(html)).to eq([ [ "نبض", "p" ], [ "العمل", "w" ] ])
      end
    end

    it "matches the app name in both locales" do
      %i[en ar].each do |locale|
        I18n.with_locale(locale) do
          text = Nokogiri::HTML.fragment(helper.brand_wordmark(work_class: "w", pulse_class: "p")).text
          expect(text).to eq(I18n.t("app_name"))
        end
      end
    end
  end

  describe "Arabic brand name" do
    it "leaves no old transliteration or Latin brand name in the Arabic locale" do
      arabic = Rails.root.join("config/locales/ar.yml").read
      expect(arabic).not_to include("ووركبلس", "وورك بلس", "WorkPulse")
      expect(I18n.t("app_name", locale: :ar)).to eq("نبض العمل")
    end
  end

  describe "PWA manifests" do
    %w[public/manifest.json app/views/pwa/manifest.json.erb].each do |path|
      context path do
        let(:icons) { JSON.parse(Rails.root.join(path).read).fetch("icons") }

        it "references only existing, current-version icon files" do
          icons.each do |icon|
            expect(icon["src"]).to end_with("?v=#{version}")
            expect(public_file(icon["src"])).to exist, "missing #{icon['src']}"
          end
        end

        it "declares PNG sizes that match the files" do
          icons.select { |i| i["type"] == "image/png" }.each do |icon|
            png = public_file(icon["src"]).binread(24)
            width, height = png[16, 8].unpack("NN")
            expect("#{width}x#{height}").to eq(icon["sizes"]), "size mismatch for #{icon['src']}"
          end
        end

        it "provides full-bleed maskable icons at 192 and 512" do
          maskable = icons.select { |i| i["purpose"] == "maskable" }.map { |i| i["sizes"] }
          expect(maskable).to contain_exactly("192x192", "512x512")
        end
      end
    end
  end

  describe "static references outside the helper" do
    it "keeps offline.html and the service worker on the current asset version" do
      offline = public_dir.join("offline.html").read
      worker = public_dir.join("service-worker.js").read

      expect(offline).to include(%(src="/icon.png?v=#{version}"))
      expect(worker.scan(%r{"(/[^"]+\.(?:png|json)[^"]*)"}).flatten).to all(end_with("?v=#{version}"))
    end
  end
end
