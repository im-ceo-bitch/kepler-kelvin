use kelvin_engine::{Store,runtime::{RemoteRequest,run_remote,parse_codex,parse_claude}};
use serde_json::json;
use uuid::Uuid;
#[test]
fn exact_receipt_and_recovery(){
 let d=tempfile::tempdir().unwrap(); let path=d.path().join("q.sqlite");
 let mut store=Store::open(&path).unwrap();
 let id=Uuid::new_v4().to_string();
 let request=RemoteRequest{id:id.clone(),mode:"tool".into(),text:"system.health".into(),may_execute:true};
 let one=run_remote(&mut store,&path,request.clone()).unwrap();
 assert_eq!(one.outcome,"completed");assert_eq!(one.provider,"local");
 drop(store);
 let mut store=Store::open(&path).unwrap();
 let two=run_remote(&mut store,&path,RemoteRequest{may_execute:false,..request.clone()}).unwrap();
 assert_eq!(one.receipt,two.receipt);assert_eq!(one.text,two.text);
 store.acknowledge_delivered(&one.receipt,kelvin_engine::now_ms()).unwrap();
 assert!(store.pending_receipts().unwrap().is_empty());
 assert!(run_remote(&mut store,&path,RemoteRequest{text:"mac.permissions".into(),..request}).is_err());
 let stopped=RemoteRequest{id:Uuid::new_v4().to_string(),mode:"answer".into(),text:"must not call".into(),may_execute:false};
 let uncertain=run_remote(&mut store,&path,stopped.clone()).unwrap();
 assert_eq!(uncertain.outcome,"uncertain");
 assert_eq!(uncertain.receipt,run_remote(&mut store,&path,RemoteRequest{may_execute:true,..stopped}).unwrap().receipt);
}
#[test]
fn outputs_are_verified_and_no_tools(){
 let good=[json!({"type":"thread.started"}),json!({"type":"turn.started"}),json!({"type":"item.completed","item":{"type":"agent_message","text":"answer"}}),json!({"type":"turn.completed"})].iter().map(|v|v.to_string()).collect::<Vec<_>>().join("\n");
 assert_eq!(parse_codex(&good).unwrap(),"answer");
 assert!(parse_codex(&good.replace("turn.completed","turn.failed")).is_err());
 assert!(parse_codex(&good.replace("agent_message","command_execution")).is_err());
 assert!(parse_codex("{\"type\":\"turn.completed\"}").is_err());
 assert_eq!(parse_claude(r#"{"type":"result","subtype":"success","is_error":false,"result":"answer"}"#).unwrap(),"answer");
 assert!(parse_claude(r#"{"type":"result","subtype":"error","is_error":true,"result":"no"}"#).is_err());
}

#[test]
fn protocol_2_route_identity_and_receipt_replay(){
 use kelvin_engine::{parity::RoutedRequest,runtime::run_routed_remote};
 let d=tempfile::tempdir().unwrap();
 let path=d.path().join("q.sqlite");
 let mut store=Store::open(&path).unwrap();
 let r=RoutedRequest{id:Uuid::new_v4().to_string(),mode:"tool".into(),text:"agents.list".into(),
   may_execute:true,protocol_version:2,agent:"sales-agency".into(),provider_preference:"auto".into()};
 let a=run_routed_remote(&mut store,&path,r.clone()).unwrap();
 assert_eq!(a.provider,"local");assert_eq!(a.outcome,"completed");
 assert!(a.text.contains("sales-linkedin"));
 let replay=run_routed_remote(&mut store,&path,RoutedRequest{may_execute:false,..r.clone()}).unwrap();
 assert_eq!(a.receipt,replay.receipt);
 assert!(run_routed_remote(&mut store,&path,RoutedRequest{agent:"kelvin".into(),..r.clone()}).is_err());
 assert!(run_routed_remote(&mut store,&path,RoutedRequest{text:"mac.frontmost".into(),..r}).is_err());
}
