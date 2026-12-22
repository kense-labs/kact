# Homebrew Formula for kense-labs/tap/kact
# Install: brew install kense-labs/tap/kact
class Kact < Formula
  desc "Pure-K local dev orchestrator, 6-arch cross-platform build system & Git VM-as-Code"
  homepage "https://kense-labs.github.io/kact/"
  version "0.6.0"
  license "MIT"

  on_macos do
    on_arm do
      url "https://github.com/kense-labs/kact/releases/download/v#{version}/kact-v#{version}-macos-arm64.tar.gz"
      sha256 "c166044e23fc1d86517b55e6a454c28fe141dbbf66189538fad9ad6ea38444bb"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/kense-labs/kact/releases/download/v#{version}/kact-v#{version}-linux-x64.tar.gz"
      sha256 "41b515a95f13b0f543c578c4eae41212d714bc91073ac031a2d0e35354e89270"
    end
    on_arm do
      url "https://github.com/kense-labs/kact/releases/download/v#{version}/kact-v#{version}-linux-arm64.tar.gz"
      sha256 "4be57088624e0d0449aa1246a4488faec118e20e6a2ef0282b5816c78a923a56"
    end
  end

  def install
    bin.install "kact"
    bin.install "k3s" if File.exist?("k3s")
  end

  test do
    assert_match "kact", shell_output("#{bin}/kact --version")
  end
end
