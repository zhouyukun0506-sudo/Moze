import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
void main(){
 testWidgets('edit after local save must not appear saved',(t)async{
  final states=<String,dynamic>{};
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel,(call)async{
   final args=call.arguments as Map?;
   if(call.method=='saveWidgetState')states[args!['key']]=args['state'];
   if(call.method=='getWidgetState')return states[args!['key']]??{};
   return null;
  });
  await t.pumpWidget(MaterialApp(home:Scaffold(body:SingleChildScrollView(child:FlutterIuiCard(messageId:'m',cardIndex:0,stateScope:'local|b||t',persistState:true,allowFileActions:true,root:const {'kind':'email-draft','to':'qa@example.test','subject':'draft','body':'first'},rev:0,onPress:(_,__)async{},onPrompt:(_){})))));
  await t.pumpAndSettle();
  await t.tap(find.text('Save local draft'));await t.pumpAndSettle();
  final saved=find.text('Local draft saved · Not sent');
  expect(saved,findsOneWidget);
  await t.enterText(find.byType(TextField).last,'second');
  await t.pumpAndSettle();
  print('after edit saved badge=${saved.evaluate().length}, stored=${states.values.map((s)=>s["body"])}, visible=${t.widget<TextField>(find.byType(TextField).last).controller!.text}');
  expect(saved,findsNothing);
 });
}
