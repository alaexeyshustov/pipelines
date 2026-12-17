# Renders the binary eval fixtures. Run: bundle exec ruby evals/support/generate_fixtures.rb
require "ferrum"

BLANKED_BLOCK = 6 # blank-line separated block of source.md: body paragraph 3

root = Pathname(__dir__).join("../documents").expand_path
blocks = root.join("ocr_blanked_paragraph/context/source.md").read.split(/\n{2,}/)
body = blocks.each_with_index.map do |block, index|
  style = index == BLANKED_BLOCK ? ' style="color:#fff"' : ""
  "<p#{style}>#{block.gsub("\n", "<br>")}</p>"
end
html = "<body style='margin:0;padding:30px;font:20px/1.4 Georgia,serif;background:#fff;color:#000'>#{body.join}</body>"

browser = Ferrum::Browser.new(window_size: [ 1000, 900 ])
browser.content = html
browser.screenshot(path: root.join("ocr_blanked_paragraph/context/scan.png").to_s, full: true)
browser.content = "<body></body>"
browser.pdf(path: root.join("ocr_empty_scan/context/blank.pdf").to_s, format: :A4)
browser.quit
