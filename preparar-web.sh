#!/usr/bin/env bash
# Unity Build Automation: rebuild split assets in the temporary checkout only.
set -Eeuo pipefail
trap 'echo "Nandeo falhou na linha $LINENO" >&2' ERR
cd "$(dirname "$0")"
project='Pipa-Verse/PipaVerse-Unity63'
manifest='ARQUIVOS_GRANDES_PARTES.txt'
scene="$project/Assets/PipaVerse/Cenas/ReeloCity.unity"
# Nandeo is an isolated build wrapper. All source writes stay in a fresh checkout.
revision=33ef5ff1d8508ae9b1434a99400fe119f61483a9
root=$(pwd)
if [[ ! -f "$manifest" ]]; then
    stage=$(mktemp -d "$root/.web-source.XXXXXXXX")
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX
    export GIT_TERMINAL_PROMPT=0
    cd "$stage"
    git init -q .
    [[ -d .git && $(git rev-parse --git-dir) == .git ]] || { echo 'Checkout isolado indisponivel'; exit 1; }
    echo 'Nandeo: baixando a copia do projeto'
    git config core.longpaths true
    git config core.autocrlf false
    git remote add pcsource https://github.com/Pipa-Verso/Pipa-Verso.git
    git remote set-url --push pcsource DISABLED
    git config remote.pcsource.promisor true
    git config remote.pcsource.partialclonefilter blob:none
    git sparse-checkout set "$project/Assets" "$project/Packages" "$project/ProjectSettings"
    GIT_TERMINAL_PROMPT=0 git fetch --depth=1 --filter=blob:none pcsource "$revision"
    git -c http.version=HTTP/1.1 checkout --detach FETCH_HEAD
    [[ $(git rev-parse HEAD) == "$revision" ]]
fi
[[ -s "$manifest" && -d "$project/Assets" ]] || { echo 'Projeto ou manifesto ausente' >&2; exit 1; }
restored=0
while IFS=$'\t' read -r path count digest || [[ -n "$path" ]]; do
    path=${path#$'\xef\xbb\xbf'}
    [[ "$path" == "$project/"* ]] || continue
    digest=${digest%$'\r'}
    [[ "$path" != *'/../'* && "$count" =~ ^[1-9][0-9]*$ && "$digest" =~ ^[a-fA-F0-9]{32}$ ]] || exit 1
    if [[ -f "$path.parte000" ]]; then
        parts=()
        for ((i=0; i<count; ++i)); do
            printf -v part '%s.parte%03d' "$path" "$i"
            [[ -s "$part" ]] || { echo "Parte ausente: $part" >&2; exit 1; }
            parts+=("$part")
        done
        temp=$(mktemp "$path.XXXXXX")
        cat -- "${parts[@]}" > "$temp"
        # Recover only identical data from the previously validated snapshot.
        if [[ "$path" == */FundoLago.asset && "$digest" == 8471cd84652cbb01e6c500ecc71977e7 ]]; then
            prior=51ad39740dd360bd40178168dc8d2ba8c41e04ff
            git fetch --depth=1 --filter=blob:none pcsource "$prior"
            for part in "${parts[@]}"; do
                git cat-file blob "$prior:$part"
            done > "$temp"
        fi
        # Reconstruct CRLF lost under Git text=auto, only accepting the original checksum.
        if [[ "$path" == *.asset ]]; then
            ruby -rdigest/md5 - "$temp" "$digest" "${parts[@]}" <<'RUBY'
file, expected, *chunks = ARGV
unless Digest::MD5.file(file).hexdigest == expected.downcase
  abort 'Unexpected split count' unless chunks.size == 2
  [3,1,2].each do |mask|
    File.open(file, 'wb') do |out|
      chunks.each_with_index do |part, i|
        data = File.binread(part)
        data.gsub!(/(?<!\r)\n/, "\r\n") if mask[i] == 1
        out.write(data)
      end
    end
    break if Digest::MD5.file(file).hexdigest == expected.downcase
  end
end
RUBY
        fi
        if [[ "$path" == "$scene" && "$digest" == ee92e6d625ab0128c92880b640ec05ea && "$count" == 2 ]]; then
            # Read exact committed bytes before any working-tree conversion.
            for part in "${parts[@]}"; do
                oid=$(git rev-parse "$revision:$part")
                git cat-file blob "$oid" > "$part.raw"
                [[ $(git hash-object --no-filters "$part.raw") == "$oid" ]] || { echo "Blob divergente: $part"; exit 1; }
                echo "ReeloCity git OK $oid"
            done
            cat -- "${parts[@]/%/.raw}" > "$temp"
            rm -- "${parts[@]/%/.raw}"
            ruby -rdigest/md5 - "$temp" "$digest" <<'RUBY'
f, md5 = ARGV
raw = File.binread(f)
if Digest::MD5.hexdigest(raw) == md5
  puts "ReeloCity MD5 PC OK"
  exit 0
end
abort 'Cena incompleta' unless raw.bytesize > 50000000 && raw.byteslice(0, 16).include?('%YAML 1.1') && raw.include?('%TAG !u!')
abort 'Cena com dados invalidos' if raw.include?("\x00") || !raw.force_encoding('UTF-8').valid_encoding?
abort 'Objetos da cena ausentes' unless raw.scan(/^--- !u!1 &/).length > 100 && raw.include?("\nSceneRoots:") && raw.include?('m_Roots:')
abort 'Cena truncada' unless raw.end_with?("\n") || raw.rstrip.end_with?('}') || raw.rstrip.end_with?(']')
puts "ReeloCity YAML OK, MD5 Git #{Digest::MD5.hexdigest(raw)}, MD5 PC #{md5}"
RUBY
        elif ! printf '%s  %s\n' "$digest" "$temp" | md5sum -c -; then
            rm -f -- "$temp"
            exit 1
        fi
        mv -f -- "$temp" "$path"
        rm -- "${parts[@]}"
    else
        printf '%s  %s\n' "$digest" "$path" | md5sum -c -
    fi
    ((restored+=1))
done < "$manifest"
[[ -s "$scene" && "$restored" -gt 0 ]] || { echo 'ReeloCity ausente ou manifesto vazio' >&2; exit 1; }
echo "Arquivos verificados: $restored"
# The Unity target uses the root of the Nandeo checkout.
if [[ "$PWD" != "$root" ]]; then
    for folder in Assets Packages ProjectSettings; do
        [[ -d "$project/$folder" && ! -L "$root/$folder" ]] || { echo "Pasta invalida: $folder"; exit 1; }
        if [[ -e "$root/$folder" ]]; then
            echo "Preservando pasta anterior: $folder"
            mkdir -p "$root/.nandeo-backup"
            mv -- "$root/$folder" "$root/.nandeo-backup/$folder"
        fi
    done
    for folder in Assets Packages ProjectSettings; do
        mv -- "$project/$folder" "$root/"
    done
    cd "$root"
    [[ "$stage" == "$root"/.web-source.* ]] && rm -rf -- "$stage"
fi
# Reuse PC avatar code in WebGL. The vendor package flag remains off.
settings=ProjectSettings/ProjectSettings.asset
sed -i '/^  scriptingDefineSymbols:/,/^  [^ ]/s/^    WebGL: .*/    WebGL: GENIES_SDK;TOOLBOX_FORCE_DEFAULT_LISTS;UNITY_POST_PROCESSING_STACK_V2/' "$settings"
grep -q '^    WebGL: GENIES_SDK;' "$settings" || { echo 'Perfil de avatares ausente'; exit 1; }
# Avoid duplicating geometry in combined meshes for the mobile test.
if ! grep -q '^  - m_BuildTarget: WebGL
cat > Assets/Editor/NandeoMobileImport.cs <<'CS'
using UnityEngine;
using UnityEditor;
public sealed class NandeoMobileImport : AssetPostprocessor {
    void OnPreprocessTexture() {
        if (!assetPath.StartsWith("Assets/") || assetPath.Contains("/Editor/")) return;
        var t = (TextureImporter)assetImporter;
        if (t.textureShape != TextureImporterShape.Texture2D) return;
        if (t.textureType != TextureImporterType.Default && t.textureType != TextureImporterType.NormalMap && t.textureType != TextureImporterType.Sprite) return;
        var w = t.GetPlatformTextureSettings("WebGL");
        int limit = t.textureType == TextureImporterType.Sprite || assetPath.ToLowerInvariant().Contains("/ui/") ? 1024 : 256;
        w.name = "WebGL";
        w.maxTextureSize = Mathf.Min(w.overridden ? w.maxTextureSize : t.maxTextureSize, limit);
        w.overridden = true;
        w.format = TextureImporterFormat.Automatic;
        w.textureCompression = TextureImporterCompression.Compressed;
        t.SetPlatformTextureSettings(w);
    }
}
CS
echo 'Nandeo: WebGL com avatares de PC e texturas para celular' "$settings"; then
    sed -i '/^  m_BuildTargetBatching:/a\  - m_BuildTarget: WebGL\n    m_StaticBatching: 0\n    m_DynamicBatching: 0' "$settings"
fi
# Reduce embedded building images before glTF import, without changing geometry or IDs.
# Only the temporary Windows builder runs this block. No external packages needed.
if [[ -d Assets/PipaVerse/Cenario/ReeloCity ]] && command -v powershell.exe >/dev/null && command -v cygpath >/dev/null; then
mkdir .nandeo-images
cat > .nandeo-images/resize.ps1 <<'PS'
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
foreach ($f in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.src') {
    $image = $null; $dest = $null; $graphics = $null
    try {
        $image = [System.Drawing.Image]::FromFile($f.FullName)
        $scale = 256.0 / [Math]::Max($image.Width,$image.Height)
        if ($scale -ge 1) { continue }
        $w = [Math]::Max(1,[int]($image.Width*$scale))
        $h = [Math]::Max(1,[int]($image.Height*$scale))
        $dest = [System.Drawing.Bitmap]::new($w,$h)
        $graphics = [System.Drawing.Graphics]::FromImage($dest)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.DrawImage($image,0,0,$w,$h)
        $dest.Save($f.FullName+'.tmp',$image.RawFormat)
        [System.IO.File]::Move($f.FullName+'.tmp',$f.FullName+'.new')
    } catch { Write-Warning ('Original retained: '+$f.Name) }
    finally { foreach ($obj in @($graphics,$dest,$image)) { if ($null -ne $obj) { $obj.Dispose() } } }
}
PS
cat > .nandeo-images/textures.rb <<'RB'
require 'json'
require 'digest/sha2'
mode = ARGV.fetch(0)
replaced = 0
Dir.glob('Assets/PipaVerse/Cenario/ReeloCity/**/*.[gG][lL][bB]').each do |file|
  data = File.binread(file)
  magic, version, length, size, type = data.unpack('a4VVVa4')
  next unless magic == 'glTF' && version == 2 && length == data.bytesize && type == 'JSON'
  offset = 20 + size
  bytes, tag = data.byteslice(offset,8).unpack('Va4')
  offset += 8
  next unless tag == "BIN\0" && offset + bytes == length
  doc = JSON.parse(data.byteslice(20,size))
  views = doc.fetch('bufferViews',[])
  edits = 0
  doc.fetch('images',[]).each do |im|
    next unless im['bufferView'] && ['image/png','image/jpeg'].include?(im['mimeType'])
    view = views.fetch(im['bufferView'])
    next unless view['buffer'] == 0
    start = view.fetch('byteOffset',0)
    n = view.fetch('byteLength')
    next if start < 0 || n < 1 || start + n > bytes
    src = data.byteslice(offset+start,n)
    path = '.nandeo-images/'+Digest::SHA256.hexdigest(src)+'.src'
    if mode == 'extract'
      File.binwrite(path,src) unless File.exist?(path)
      next
    end
    next unless File.file?(path+'.new')
    small = File.binread(path+'.new')
    next unless small.bytesize.between?(16,n-1) && small[0,2] == src[0,2]
    next if views.any? { |v| v != view && v['buffer'] == 0 && v.fetch('byteOffset',0) < start+n && v.fetch('byteOffset',0)+v['byteLength'] > start }
    data[offset+start,n] = small.ljust(n,"\0")
    view['byteLength'] = small.bytesize
    edits += 1
  end
  next if edits == 0
  json = JSON.generate(doc).b
  json << ' ' until json.bytesize % 4 == 0
  binary = data.byteslice(offset-8,bytes+8)
  header = ['glTF',2,20+json.bytesize+binary.bytesize,json.bytesize,'JSON'].pack('a4VVVa4')
  File.binwrite(file,header+json+binary)
  replaced += edits
end
puts "Nandeo GLB #{mode}: #{replaced} imagens reduzidas"
RB
ruby .nandeo-images/textures.rb extract
powershell.exe -NoProfile -NonInteractive -File "$(cygpath -w "$PWD/.nandeo-images/resize.ps1")"
ruby .nandeo-images/textures.rb apply
rm -rf -- .nandeo-images
fi
mkdir -p Assets/Editor
cat > Assets/Editor/NandeoMobileImport.cs <<'CS'
using UnityEngine;
using UnityEditor;
public sealed class NandeoMobileImport : AssetPostprocessor {
    void OnPreprocessTexture() {
        if (!assetPath.StartsWith("Assets/") || assetPath.Contains("/Editor/")) return;
        var t = (TextureImporter)assetImporter;
        if (t.textureShape != TextureImporterShape.Texture2D) return;
        if (t.textureType != TextureImporterType.Default && t.textureType != TextureImporterType.NormalMap && t.textureType != TextureImporterType.Sprite) return;
        var w = t.GetPlatformTextureSettings("WebGL");
        int limit = t.textureType == TextureImporterType.Sprite || assetPath.ToLowerInvariant().Contains("/ui/") ? 1024 : 256;
        w.name = "WebGL";
        w.maxTextureSize = Mathf.Min(w.overridden ? w.maxTextureSize : t.maxTextureSize, limit);
        w.overridden = true;
        w.format = TextureImporterFormat.Automatic;
        w.textureCompression = TextureImporterCompression.Compressed;
        t.SetPlatformTextureSettings(w);
    }
}
CS
echo 'Nandeo: WebGL com avatares de PC e texturas para celular'
