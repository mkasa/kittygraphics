# kittygraphics

[English](README.md) | 日本語

[Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/)
を使って、R のプロットをターミナルの中に表示するグラフィックスデバイスです。
[terminalgraphics](https://codeberg.org/djvanderlaan/terminalgraphics) の
Sixel デバイスと同じ使い勝手を目指しています。

```r
library(kittygraphics)
kitty()        # デバイスを開く
plot(cars)     # コマンドの直下にプロットが表示される
```

## インストール

```r
# install.packages("remotes")
remotes::install_github("mkasa/kittygraphics")
```

このリポジトリを clone した場合は `R CMD INSTALL .` でも入ります。

依存パッケージは ragg だけです。C コンパイラが必要です。Linux と macOS
で動きます(Windows ネイティブの R は対象外で、WSL は対象です)。

## 動作

- **配置**: 画像は Unicode プレースホルダー(U+10EEEE)で配置します。
  スクロールしても画像が文字と一緒に動き、tmux の中でも表示が崩れません。
- **転送**: 起動時にターミナルへ問い合わせ、R が作った POSIX 共有メモリを
  ターミナルが読めれば共有メモリ(`t=s`)で送ります。読めなければ(SSH 越し
  など)zlib 圧縮した RGBA をインライン(`t=d`)で送ります。
- **tmux**: エスケープシーケンスを tmux のパススルーで包んで外側の
  ターミナルに届けます。共有メモリが使えるかどうかの問い合わせも
  パススルー経由で行うので、ローカルの tmux では共有メモリになります。
  `allow-passthrough` が必要です。

  ```tmux
  set -g allow-passthrough on
  ```

- **画像 ID**: 32 ビットの ID のうち下位 24 ビットは画像ごとの乱数で、
  プレースホルダーの前景色(24 ビットカラー)に入ります。最上位の 8 ビットは
  R のプロセス ID の下位 8 ビットで、3 つ目のダイアクリティックに入ります。
  プロセス ID の下位 8 ビットが異なる R どうしで ID が重なることは
  ありません。

  tmux が外側のターミナルに 24 ビットカラーを通さない設定(クライアントの
  機能に `RGB` がない)のときは、色が 256 色に丸められて ID が壊れるので、
  前景色には 1〜255 の乱数だけを入れます。上位 8 ビットは同じです。

- **解像度**: プロットは、占めるセルのピクセル数ちょうどで描きます。
  ターミナル側で拡大縮小が起きないので、にじみません。そのために必要な
  セルのピクセルサイズは、`kitty_term_dim()` がターミナルのウィンドウサイズか、
  ターミナルへの問い合わせ(`CSI 16 t`、または `CSI 14 t` と `CSI 18 t`)で
  調べます。tmux の中では、tmux 自身が外側のターミナルのセルサイズを
  知らないことがあるので、必ずパススルー経由で問い合わせます。応答しない
  WezTerm に限り、最後の手段として `wezterm cli` を使います。プロットが
  ぼやけるときは `kitty_term_dim()` の値を確認し、違っていれば
  `kittygraphics.cell_size` を設定するか、`kittygraphics.scale` で画素数を
  増やしてください。

現在の判定結果は `kitty_support()` で確認できます。詳しい説明は
ビネット(`vignette("kittygraphics")`)にあります。

```
> kitty_support()
Kitty graphics protocol
  supported:     yes
  terminal:      wezterm (inside tmux)
  shared memory: yes
  transmission:  shm
  placement:     placeholder (rgb ids)
```

## 関数

| 関数 | 内容 |
| --- | --- |
| `kitty(width, height, units, res, scale, ...)` | デバイスを開く。サイズ省略時はターミナルの幅に合わせ、ターミナルのサイズ変更にも追従する |
| `kitty_flush()` | 変更のあったプロットをいま表示する(関数の途中で表示したいとき) |
| `kitty_replot()` | 現在のプロットをもう一度表示する |
| `kitty_off()` | 残りを表示してデバイスを閉じる |
| `kitty_image(x, cols, rows)` | PNG ファイルやラスターを表示する |
| `kitty_clear()` | 画面上の画像を消す |
| `kitty_support(refresh)` | ターミナルの対応状況と転送方法 |
| `kitty_term_dim()` | ターミナルの行数・桁数とセルのピクセルサイズ |

## オプション

| オプション | 既定値 | 内容 |
| --- | --- | --- |
| `kittygraphics.transmission` | `"auto"` | `"shm"` / `"direct"` で転送方法を固定 |
| `kittygraphics.placement` | `"auto"` | `"cursor"` でプレースホルダーを使わずカーソル位置に置く(tmux の外のみ) |
| `kittygraphics.timeout` | `2` | 問い合わせの応答を待つ秒数 |
| `kittygraphics.force` | `FALSE` | 応答がなくても画像を送る |
| `kittygraphics.compress` | `TRUE` | インライン転送を圧縮する |
| `kittygraphics.aspect` | `0.7` | 既定の縦横比(高さ / 幅) |
| `kittygraphics.res` | セル高から計算 | 解像度(ppi) |
| `kittygraphics.scale` | `1` | ターミナルの 1 ピクセルあたりの画像ピクセル数。`2` で縦横 2 倍の画素数で描く |
| `kittygraphics.cell_size` | 自動取得 | セルのピクセルサイズ `c(幅, 高さ)` |

転送・配置に関するオプションを変えたあとは `kitty_support(refresh = TRUE)`
を呼んでください。

## 制限

- プレースホルダーの仕様上、画像は縦横とも 297 セルまでです。
- tmux の中では、問い合わせの応答がアクティブなペインにキー入力として
  戻ってきます。R のペインがアクティブでないときに最初のプロットを描くと
  応答を受け取れず、ターミナル名から対応を推定してインライン転送に
  なります(`kitty_support()` に `assumed` と出ます)。
  `kitty_support(refresh = TRUE)` で判定し直せます。
- 共有メモリで送った画像をターミナルが読まなかった場合(tmux が
  パススルーを捨てたときなど)、残ったオブジェクトは 5 秒後以降の次の描画時か
  R の終了時に削除します。
- ターミナルの応答は、入力済みのキー(貼り付けたスクリプトの続きなど)と
  同じ待ち行列に届きます。応答と一緒に読んでしまった入力は、tmux の中では
  `tmux send-keys` で、それ以外では `TIOCSTI` で戻します。最近の Linux
  カーネルは `TIOCSTI` を無効にしているので、tmux の外で入力が残っている
  ときは問い合わせを後回しにします(`kitty_support()` に `deferred` と出ます)。
  その間はグラフィックス対応とみなしてインラインで送り、入力が空になった
  次の描画で判定します。`.Rprofile` で `kittygraphics::kitty_support()` を
  呼んでおけば、最初から判定済みになります。

## 開発

`tests/` は端末なしで確かめられる部分のテストです。それ以外は、プロトコルを
実装した端末の役をする `tools/fake_terminal.py` で確かめます。疑似端末の中で
R(または R を動かす tmux)を実行し、問い合わせに答え、受け取った画像と
プレースホルダーを報告します。`tools/check.sh` は、インストール済みの
パッケージをこれに対して十数通りの状況で動かします。ローカルとリモートの
端末、tmux の有無、スクリプトの貼り付け、セルサイズの取得方法の違いです。

```sh
R CMD INSTALL . && tools/check.sh      # -v で端末が受け取った内容も表示
```

python3 が必要で、tmux のシナリオには tmux も必要です。全体で 4 分ほど
かかります。
