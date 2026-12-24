import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';

void main(){
 for(final spec in <Map<String,Object?>>[
  {'kind':'doc-review','path':'inbox/A.txt','edits':[{'section':'1','before':'abc','after':'def'}]},
  {'kind':'spreadsheet','columns':['姓名','金额'],'rows':[['A','123']]},
 ]){
  for(final injected in [false,true]){
   testWidgets('${spec["kind"]} explicitHost=$injected',(t) async {
    final methods=<String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel,(call)async{
     methods.add(call.method);
     if(call.method=='getActiveWorkspace')return {'mode':'local','id':null};
     if(call.method=='getSurfaceSnapshot')return {'workspaceRoot':'/mock','fileActionProtocol':1,'files':[{'path':'/mock/inbox/A.txt','originKind':'workspace','name':'A.txt','size':3,'modified':1}]};
     if(call.method=='readFilePreview')return 'abc';
     return null;
    });
    await t.pumpWidget(MaterialApp(home:Scaffold(body:SingleChildScrollView(child:FlutterIuiCard(messageId:'m',cardIndex:0,stateScope:'local|b||t',persistState:true,allowFileActions:true,root:spec,rev:0,batchHost:injected?const ChannelIuiBatchHost():null,onPress:(_,__)async{},onPrompt:(_){})))));
    for(int i=0;i<12;i++){await t.pump(const Duration(milliseconds:50));}
    final action=spec['kind']=='doc-review'?'另存采纳副本':'导出 CSV 并回读验证';
    print('action=$action explicitHost=$injected count=${find.text(action).evaluate().length} methods=$methods');
    expect(find.text(action),findsOneWidget);
   });
  }
 }
}
