require "spec"
require "../src/garnet-ui-raster"
require "garnet-ui/testing"

alias R = Garnet::Raster
alias UIR = Garnet::UIRaster

def red : R::RGBA
  R::RGBA.hex("#ff0000")
end

def document_with_layer(width = 64, height = 64) : R::Document
  document = R::Document.new(width, height)
  document.apply([R::AddLayer.new("ink")] of R::Operation)
  document
end
