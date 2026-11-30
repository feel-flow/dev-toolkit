# worktreeセッションのcleanup経路


PR headを保持する**自分の**linked worktreeから続ける場合は、そのまま**PR番号を明示して** `/merge-cleanup <PR番号>` を実行する。PRがMERGED・作業ツリーがclean（既存の未コミット変更ガードと同じ判定）・`git fetch origin <base>` に成功のすべてを満たすとき、スクリプトが自動で `origin/<base>` のdetached HEADへ切り替えてswitchなし掃除モードへ進む（baseを保持する他worktreeのcheckoutには触れない）。

いずれかを満たさない場合（未コミット変更・`git fetch` 失敗等）は破壊処理の前に中断する。`reset --hard`・`switch -C`・他セッションのcheckout変更で押し切らず、案内に従って原因を解消したうえでこのworktreeで `git fetch origin <base> && git switch --detach origin/<base>` を実行し、同じコマンドを再実行する。自分の現在のworktree自体は残るため、detachした元のブランチ名・リモートhead削除・ローカルhead削除・base最新化・残したworktreeをサマリーで個別に確認し、base復帰の見送りは見送りとして報告する。

その後の `/ace-curate <PR番号>` と `/retrospective` は、知見を書き始める**前**に同じ自分のworktreeを最新の `origin/<default-branch>` へdetachする（[ace-curateのworktree手順](../../ace-curate/references/curate.md#worktreeセッションからの知見記録)）。cleanupのbaseとrepositoryのdefaultを同一視しない。knowledgeのadd保留・未コミット変更がある状態で切り替えない。detached HEAD の現在のworktreeを残した事実も報告し、使用中のworktreeを削除しない。

## 取り残しブランチ

`worktree-agent-*` はworktree未使用・baseの祖先または同じbaseへマージ済みsame-repo PRのhead OID完全一致・origin同名refなしを全て実測してから削除する。保持中worktreeはunlock/removeせず、不明なら理由付きで残す。dry-runも同じ条件で候補を表示する。
