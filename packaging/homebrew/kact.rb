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
      sha256 "REPLACE_WITH_MACOS_ARM64_SHA256"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/kense-labs/kact/releases/download/v#{version}/kact-v#{version}-linux-x64.tar.gz"
      sha256 "REPLACE_WITH_LINUX_X64_SHA256"
    end
    on_arm do
      url "https://github.com/kense-labs/kact/releases/download/v#{version}/kact-v#{version}-linux-arm64.tar.gz"
      sha256 "REPLACE_WITH_LINUX_ARM64_SHA256"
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
