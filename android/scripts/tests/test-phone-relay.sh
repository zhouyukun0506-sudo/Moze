#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
version="$(sed -nE 's!.*gradle-([0-9.]+)-(bin|all)\.zip.*!\1!p' gradle/wrapper/gradle-wrapper.properties)"
lib="$(find "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists" -type d -path "*/gradle-$version/lib" -print -quit)"
test -d "$lib" || { echo "Prepare the Gradle wrapper first" >&2; exit 1; }
classes="$(mktemp -d)"
trap 'rm -rf "$classes"' EXIT
d=app/src/main/java/com/openmausbot/android
java -cp "$lib/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -cp "$(find "$lib" -name 'kotlin-stdlib-[0-9]*.jar' -print -quit):$(find "$lib" -name 'gson-[0-9]*.jar' -print -quit)" \
  "$d/PhoneCollaborationPolicy.kt" scripts/tests/PhoneCollaborationPolicyTest.kt \
  "$d/PhoneWorkspaceSnapshot.kt" "$d/PhoneRelayGuard.kt" "$d/PhoneRelayNetwork.kt" \
  "$d/feature/flutter/PhoneChatProgress.kt" "$d/feature/flutter/PhoneProgressFeed.kt" \
  scripts/tests/PhoneChatProgressTest.kt \
  "$d/feature/flutter/PhoneRelayChatProjection.kt" scripts/tests/PhoneRelayGuardTest.kt -d "$classes"
for name in valid expired; do
  start=()
  if [ "$name" = expired ]; then start=(-startdate '-3d'); fi
  keytool -genkeypair -alias "$name" -keyalg EC -groupname secp256r1 -validity 1 ${start[@]+"${start[@]}"} \
    -dname 'CN=synthetic.invalid' -storetype PKCS12 -keystore "$classes/client-test.p12" -storepass fixture-only >/dev/null
done
node --experimental-strip-types --input-type=module - "$classes/fixtures.json" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {createPhoneRelay} from '../upstream/companion/src/phone-relay.ts';
const subject = 'synthetic_phone';
const relay = createPhoneRelay(() => 151);
const thread = {botId:'helper',threadId:'hand_off'};
const clientId = 'moze_'+'a'.repeat(64);
const samples = {
  'photo.recent':{}, 'chat.photo':{...thread,text:'',clientId,photoId:'00000000-0000-4000-8000-000000000001'},
  'chat.file':{...thread,text:'hello',clientId,name:'example.txt',data:'YWJj'},
  'search.read':{query:'样本'},
  'chat.read':thread, 'chat.draft':{...thread,text:'草稿 🎞',expectedDraft:''}, 'chat.send':{...thread,text:'请接续'},
  'file.list':{}, 'file.read':{fileId:'file_fixture'}, 'file.write':{name:'测试.txt',data:'Zm9v'},
  'chat.anchor':{botId:'bot1',threadId:'thread1',messageId:'m1'}, 'chat.attach':{botId:'bot1',threadId:'thread1',name:'doc.txt',data:'YWJj'},
  'clipboard.offer':{text:'显式粘贴'}, 'clipboard.read':{}, 'photo.capture':{}, 'task.list':{},
  'terminal.read':{}, 'terminal.input':{sessionId:'synthetic_pty',text:'sample text'},
  'notice.list':{}, 'notice.decide':{...thread,requestId:'r1',decision:'deny'},
};
const success = {
  'photo.recent':{items:[]},'chat.photo':{accepted:true},'chat.file':{accepted:true},'search.read':{items:[]},
  'chat.read':{title:'测试',draft:'',messages:[]}, 'chat.draft':{saved:true}, 'chat.send':{accepted:true},
  'file.list':{items:[]}, 'file.read':{name:'测试.txt',data:'Zm9v'}, 'file.write':{name:'测试.txt',saved:true},
  'chat.anchor':{saved:true}, 'chat.attach':{saved:true},
  'clipboard.offer':{accepted:true}, 'clipboard.read':{text:'显式粘贴'}, 'photo.capture':{name:'capture.jpg',data:'/9j/2Q=='}, 'task.list':{items:[]},
  'terminal.read':{sessions:[]}, 'terminal.input':{accepted:true},
  'notice.list':{items:[]}, 'notice.decide':{accepted:true},
};
const rows = Object.entries(samples).map(([kind,body]) => {
  const { id } = relay.request(subject, {v:1,kind,body});
  assert.ok(id);
  const { request } = relay.poll(subject, {v:1});
  assert.equal(request.id,id);
  assert.equal(relay.poll(subject,{v:1}).request,null);
  assert.equal(relay.check(subject,{v:1,id}).remainingMs,90000);
  assert.equal(relay.finish(subject,{v:1,id,status:'ok',body:success[kind]}).accepted,true);
  assert.equal(relay.result(subject,id).status,'ok');
  return request;
});
fs.writeFileSync(process.argv[2], JSON.stringify(rows));
JS
java -cp "$lib/*:$classes" com.openmausbot.android.PhoneRelayGuardTestKt "$classes/client-test.p12" "$classes/fixtures.json"
java -cp "$lib/*:$classes" com.openmausbot.android.PhoneCollaborationPolicyTestKt
java -cp "$lib/*:$classes" com.openmausbot.android.feature.flutter.PhoneChatProgressTestKt
