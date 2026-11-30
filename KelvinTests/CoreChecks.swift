import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@main struct CoreChecks {
    static func main() async throws {
        var count=0
        func check(_ condition:Bool,_ description:String){if !condition{fatalError(description)};count+=1;print("PASS: \(description)")}
        let a=Workspace(name:"A"), b=Workspace(name:"B")
        var archive=Archive.migrated(workspaces:[a,b],drafts:["old"],discovery:["role":"dev"])
        check(archive.conversations.count==1,"migration retains drafts")
        check(archive.discovery["role"]=="dev","migration retains discovery")
        check(archive.workspaces==[a,b],"migration retains workspace IDs")
        try archive.validate()
        archive.memories=[MemoryRecord(workspace:a.id,category:"work",text:"project alpha",shareWithModel:true),MemoryRecord(workspace:b.id,category:"work",text:"project beta",shareWithModel:true),MemoryRecord(workspace:a.id,category:"work",text:"project secret")]
        check(ContextEngine.relevant(archive,workspace:a.id,query:"project").isEmpty,"memory consent off by default")
        archive.preferences.shareMemory=true
        check(ContextEngine.relevant(archive,workspace:a.id,query:"project").map(\.text)==["project alpha"],"isolation and record consent")
        check(ContextEngine.relevant(archive,workspace:nil,query:"project").isEmpty,"personal scope isolation")
        let encoded=try JSONEncoder().encode(archive);let roundtrip=try JSONDecoder().decode(Archive.self,from:encoded);check(roundtrip==archive,"archive round trip")
        let package=try MemoryPackage.encode(archive);let decoded=try MemoryPackage.decode(package);check(decoded==archive,"portable ZIP package round trip")
        var corrupt=package;corrupt[50] ^= 1;do{_=try MemoryPackage.decode(corrupt);fatalError("corrupt ZIP accepted")}catch{check(true,"reject corrupted archive")}
        var invalid=archive;invalid.workspaces=[];do{try invalid.validate();fatalError("orphan allowed")}catch{check(true,"reject orphan scope")}
        invalid=archive;invalid.workspaces.append(a);do{try invalid.validate();fatalError("duplicate allowed")}catch{check(true,"reject duplicate ID")}
        archive.deleteWorkspace(a.id);check(archive.memories.count==1 && archive.workspaces==[b],"workspace deletion isolates others")
        var conversation=Conversation(title:"x");conversation.messages=[Message(role:.user,text:"old"),Message(role:.assistant,text:"unfinished",incomplete:true),Message(role:.user,text:"new")]
        check(ContextEngine.history(conversation,maxCharacters:3).map(\.text)==["new"],"context budget")
        check(ContextEngine.history(conversation).map(\.text)==["old","new"],"exclude unfinished responses")
        for p in Provider.allCases {
            let req=try p.request(model:"valid-model",key:"test-key-only",messages:[Message(role:.user,text:"hello")],system:"context")
            check(req.url?.host==p.host,"\(p.id) fixed endpoint")
            check(!(String(data:req.httpBody!,encoding:.utf8)!.contains("test-key-only")),"\(p.id) no API key in model body")
            do{_=try p.request(model:"../malicious",key:"test",messages:[],system:"");fatalError("invalid model accepted")}catch{check(true,"\(p.id) invalid path rejected")}
        }
        let o=try Provider.openAI.event(#"{"choices":[{"delta":{"content":"hello"},"finish_reason":null}]}"#);check(o.text=="hello" && !o.finished,"OpenAI text event")
        let od=try Provider.openAI.event("[DONE]");check(od.finished,"OpenAI done")
        let c=try Provider.anthropic.event(#"{"type":"content_block_delta","delta":{"text":"hello"}}"#);check(c.text=="hello","Claude text event")
        let cd=try Provider.anthropic.event(#"{"type":"message_stop"}"#);check(cd.finished,"Claude done")
        let g=try Provider.gemini.event(#"{"candidates":[{"content":{"parts":[{"text":"hidden","thought":true},{"text":"hello"}]},"finishReason":"STOP"}]}"#);check(g.text=="hello" && g.finished,"Gemini text, exclude thoughts")
        do{_=try Provider.openAI.event(#"{"choices":[{"finish_reason":"length"}]}"#);fatalError("truncation accepted")}catch{check(true,"truncation not success")}
        do{_=try Provider.anthropic.event(#"{"type":"error"}"#);fatalError("error accepted")}catch{check(true,"stream error rejected")}
        let good = LocalOperation.uploadZIP(owner:"kepler",repo:"kelvin",branch:"main",name:"kelvin-update-001.zip")
        try good.validate();check(good.writesExternally,"upload is a write")
        let read=LocalOperation.inspectGitHub(owner:"kepler",repo:"kelvin",sha:String(repeating:"a",count:40));try read.validate();check(!read.writesExternally,"CI read is non-mutating")
        for bad in [LocalOperation.uploadZIP(owner:"../a",repo:"kelvin",branch:"main",name:"x.zip"),.uploadZIP(owner:"a",repo:"b",branch:"main",name:"../x.zip"),.inspectGitHub(owner:"a",repo:"b",sha:"main"),.uploadZIP(owner:"a",repo:"b",branch:"main",name:"x.yml")] {do{try bad.validate();fatalError("accepted invalid operation")}catch{check(true,"reject unsafe operation")}}
        var ledger=LocalLedger();let first=LocalJob(workspace:a.id,operation:good),second=LocalJob(workspace:b.id,operation:read);try ledger.add(first);try ledger.add(second)
        check(ledger.scoped(a.id).map(\.id)==[first.id],"execution scope isolation")
        do{try ledger.update(first.id,.succeeded);fatalError("unapproved completion")}catch{check(true,"reject invalid state transition")}
        try ledger.update(first.id,.running);try ledger.update(second.id,.running);ledger.recover()
        check(ledger.jobs[0].state == .uncertain,"interrupted write requires reconciliation")
        check(ledger.jobs[1].state == .interrupted,"interrupted read can be resubmitted")
        let ledgerBytes=try JSONEncoder().encode(ledger);let recovered=try JSONDecoder().decode(LocalLedger.self,from:ledgerBytes);check(recovered.jobs==ledger.jobs,"ledger round trip")
        check(try good.credentialID(workspace:a.id) != good.credentialID(workspace:b.id),"GitHub credentials separated by workspace")
        check(RoutineDiscovery.next(["Профессия":"бухгалтер","Рутина":"работа"])?.title.contains("платежи")==true,"adaptive accounting follow-up")
        check(RoutineDiscovery.suggestions(["Инструменты":"GitHub, Excel"]).count==2,"local discovery suggests relevant tools")
        let proposal=try ToolProposal.parse(#"{"kind":"upload","owner":"kepler","repo":"kelvin","branch":"main","sha":""}"#)
        check(proposal.kind == .upload && proposal.repo == "kelvin","strict tool proposal")
        for bad in [#"{"kind":"shell","owner":"","repo":"","branch":"","sha":""}"#,#"{"kind":"upload","owner":"../secret","repo":"kelvin","branch":"main","sha":""}"#,#"{"kind":"file","owner":"","repo":"","branch":"","sha":"","command":"execute"}"#] {do{_=try ToolProposal.parse(bad);fatalError("unsafe proposal accepted")}catch{check(true,"reject unsupported tool or invalid proposal")}}
        let head=String(repeating:"a",count:40), other=String(repeating:"b",count:40)
        func run(_ id:Int64=1,_ attempt:Int=1,_ sha:String=head,_ status:String="completed",_ conclusion:String?="success") -> CIRun { CIRun(id:id,run_attempt:attempt,head_sha:sha,status:status,conclusion:conclusion) }
        func report(_ runs:[CIRun])->CIWatchReport{CIWatchReport(workflow_runs:runs,total_count:runs.count)}
        let watch=LocalOperation.watchGitHub(owner:"kepler",repo:"kelvin",sha:head,workflow:"unpack-kelvin.yml",attempts:12)
        try watch.validate();check(!watch.writesExternally,"workflow watcher is read-only")
        for bad in [LocalOperation.watchGitHub(owner:"a",repo:"b",sha:head,workflow:"../x.yml",attempts:1),.watchGitHub(owner:"a",repo:"b",sha:head,workflow:"build.yml",attempts:31),.watchGitHub(owner:"a",repo:"b",sha:head,workflow:"other",attempts:1)]{do{try bad.validate();fatalError("invalid watch accepted")}catch{check(true,"reject invalid workflow watcher")}}
        check(try CIWatch.evaluate(report([]),sha:head) == .pending,"missing CI is pending")
        check(try CIWatch.evaluate(report([run(2,1,other)]),sha:head) == .pending,"unrelated success rejected")
        check(try CIWatch.evaluate(report([run(1,1,head),run(1,2,head,"in_progress",nil)]),sha:head) == .pending,"new attempt overrides stale success")
        check(try CIWatch.evaluate(report([run(1,1,head),run(2,1,head,"completed","failure")]),sha:head) == .failed(2,"failure"),"latest failure overrides previous success")
        check(try CIWatch.evaluate(report([run(1,1,head,"completed","skipped")]),sha:head) == .failed(1,"skipped"),"skipped not success")
        check(try CIWatch.evaluate(report([run(1,1,head)]),sha:head) == .passed(1),"exact workflow success")
        do{_=try CIWatch.evaluate(CIWatchReport(workflow_runs:[],total_count:1),sha:head);fatalError("partial page accepted")}catch{check(true,"incomplete CI list rejected")}
        var polls=0, pauses=0
        let waited=try await CIWatch.poll(sha:head,attempts:3,fetch:{polls+=1;return report(polls==2 ? [run()] : [])},pause:{pauses+=1})
        check(waited == .passed(1) && polls==2 && pauses==1,"bounded poll stops after verified success")
        polls=0;pauses=0
        let timeout=try await CIWatch.poll(sha:head,attempts:3,fetch:{polls+=1;return report([])},pause:{pauses+=1})
        check(timeout == .pending && polls==3 && pauses==2,"bounded poll stops after budget")
        var cleaned=ledger;cleaned.removeFinished(in:a.id);check(cleaned.jobs.map(\.id)==[first.id,second.id],"journal cleanup retains uncertain writes and other workspaces")
        var live=LocalLedger();let liveJob=LocalJob(workspace:a.id,operation:watch);try live.add(liveJob);try live.update(liveJob.id,.running);live.removeFinished(in:a.id);check(live.jobs.count==1,"cleanup retains active tasks")
        func csv(_ s:String)->Data{Data(s.utf8)}
        let comparison=try CSVReconciliation.compare(csv("id,amount\na,0.10\nb,-25.50\nc,9\n"),csv("id,amount\na,0.1\nb,-25.51\nd,2\n"))
        check(comparison.compared==4 && comparison.differences.map(\.id)==["b","c","d"],"CSV detects mismatches and missing IDs exactly")
        check(try CSVReconciliation.compare(csv("id,amount\r\na,1.000\r\n"),csv("id,amount\na,1\n")).differences.isEmpty,"CSV CRLF and decimal equivalence")
        for invalid in ["id,amount\na,1\na,2", "id,amount\na,1x", "id,amount\na,1e6", "id,amount\na,1,2", "wrong,amount\na,1", "id,amount\n=cmd,1"]{do{_=try CSVReconciliation.parse(csv(invalid));fatalError("invalid CSV accepted")}catch{check(true,"reject malformed or ambiguous CSV")}}
        let failedJob=CIJob(id:5,run_id:1,head_sha:head,name:"build",status:"completed",conclusion:"failure")
        let wrongJob=CIJob(id:6,run_id:2,head_sha:head,name:"other",status:"completed",conclusion:"failure")
        let passedJob=CIJob(id:7,run_id:1,head_sha:head,name:"test",status:"completed",conclusion:"success")
        check(try CILogPolicy.failures(CIJobReport(total_count:3,jobs:[failedJob,wrongJob,passedJob]),run:1,sha:head).map(\.id)==[5],"only failed jobs of exact run and SHA selected")
        check(CILogPolicy.allowedDownload(URL(string:"https://pipelines.actions.githubusercontent.com/log?sig=x")!),"allow signed GitHub log host")
        for invalid in ["http://pipelines.actions.githubusercontent.com/log","https://pipelines.actions.githubusercontent.com.evil.test/log","https://localhost/log","https://user@pipelines.actions.githubusercontent.com/log","https://pipelines.actions.githubusercontent.com:444/log"] {check(!CILogPolicy.allowedDownload(URL(string:invalid)!),"reject unsafe log redirect")}
        let filtered=CILogPolicy.diagnosticLines("normal line\nerror: missing type\nerror: token=abcd\nfatal error: no module\nfailed https://private.example\nerror: ghp_fake")
        check(filtered=="error: missing type\nfatal error: no module","filter known secret markers from diagnostic lines")
        check(BrowserPolicy.proposal("https://github.com/kepler/kelvin") != nil,"browser accepts reviewed HTTPS address")
        for invalid in ["javascript:alert(1)","https://user:secret@github.com","https://github.com?token=x","https://github.com/#secret","https://127.0.0.1","https://test.local","https://github.com:444","open https://github.com"] {check(BrowserPolicy.proposal(invalid)==nil,"reject unsafe browser proposal")}
        let node=RuntimeNode(id:"node",name:"Mac",kind:"computer",seen_at:950,expires_at:2000,revoked_at:nil)
        check(node.available(at:1000),"recent node available")
        check(!node.available(at:1100),"stale node not available")
        var revoked=node;revoked.revoked_at=999;check(!revoked.available(at:1000),"revoked node not available")
        var expired=node;expired.expires_at=1000;check(!expired.available(at:1000),"expired node not available")
        let healthJob=RuntimeJob(id:"a",node_id:"node",kind:"health",state:"succeeded",created_at:0,expires_at:100,result:"healthy")
        check(!healthJob.active && healthJob.displayState.contains("Узел сообщил"),"remote health result attributed to node")
        var inconsistent=healthJob;inconsistent.result=nil;check(inconsistent.displayState=="Результат не подтверждён","inconsistent remote receipt not success")
        print("\(count) checks passed")
    }
}
