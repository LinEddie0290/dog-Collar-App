// Copy into Assets/Editor in an isolated dog-unity checkout only.
#if UNITY_EDITOR
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using UnityEditor;
using UnityEngine;

public sealed class CollarAudioAcceptance : EditorWindow
{
    [Serializable] class Request { public string scene, mode, editor, projectScene; }
    [Serializable] class Score { public float score; public bool pant; public int votes; }
    [Serializable] class Energy { public float provisional_mJ; }
    [Serializable] class Reply {
        public string type, reason, session_id, mode, acoustic_reason, imu_reason;
        public long timestamp_us, source_pc_ms;
        public int remaining_ms, ced_calls;
        public bool model_running;
        public Score prediction;
        public Energy energy;
        public float tcp_ms;
    }
    static readonly string[] Scenes = {"bark","silent","pant","weak","noise"};
    static readonly string[] Modes = {"acoustic","dual","post10","P3","P4"};
    int scene, mode;
    TcpClient client;
    ConcurrentQueue<string> queue;
    Reply state;
    string status="Disconnected", trigger="", prediction="", logPath="";
    StreamWriter log;

    [MenuItem("Tools/Dog Collar/Audio Acceptance")]
    static void Open() { GetWindow<CollarAudioAcceptance>("Audio acceptance"); }

    void StartRun() {
        StopRun();
        var req = JsonUtility.ToJson(new Request {scene=Scenes[scene], mode=Modes[mode],
            editor=Application.unityVersion, projectScene=UnityEngine.SceneManagement.SceneManager.GetActiveScene().path});
        var q = queue = new ConcurrentQueue<string>();
        var tcp = client = new TcpClient();
        status="Connecting"; trigger=prediction=logPath=""; state=null;
        new Thread(() => {
            try {
                tcp.Connect("127.0.0.1",18762);
                tcp.ReceiveTimeout=35000;
                using (var stream=tcp.GetStream())
                using (var reader=new StreamReader(stream, Encoding.UTF8)) {
                    var open=Encoding.UTF8.GetBytes(req+"\n");
                    stream.Write(open,0,open.Length);
                    string line;
                    while ((line=reader.ReadLine())!=null) {
                        if(q.Count>500) {q.Enqueue("!UI backlog"); return;}
                        q.Enqueue(line);
                    }
                    q.Enqueue("!Disconnected before end");
                }
            } catch(Exception ex) {q.Enqueue("!"+ex.Message);}
        }) {IsBackground=true}.Start();
    }

    void StopRun() {
        if(client!=null) client.Close();
        client=null; queue=null;
        if(log!=null) log.Dispose();
        log=null;
    }
    void OnDisable() {StopRun();}
    void Update() {
        if(client==null) return;
        if(!EditorApplication.isPlaying){status="Play stopped";StopRun();return;}
        string line;
        while(queue.TryDequeue(out line)) {
            if(line.StartsWith("!")) {status=line;StopRun();break;}
            var msg=JsonUtility.FromJson<Reply>(line);
            if(msg.type!="state") {
                status=msg.type=="end"?"Stream ended":"Error: "+msg.reason;
                StopRun();break;
            }
            if(log==null) {
                logPath=Path.Combine(Application.persistentDataPath,"audio-"+Guid.NewGuid().ToString("N")+".tsv");
                log=new StreamWriter(logPath,false);
                log.WriteLine("session\tt_us\tui_update_ms\tsource_pc_ms\tmode\tced_calls");
            }
            log.WriteLine(msg.session_id+"\t"+msg.timestamp_us+"\t"+DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()+"\t"+msg.source_pc_ms+"\t"+msg.mode+"\t"+msg.ced_calls);
            if(msg.timestamp_us%1000000==0) log.Flush();
            status=msg.session_id; state=msg;
            if(!String.IsNullOrEmpty(msg.acoustic_reason)||!String.IsNullOrEmpty(msg.imu_reason))
                trigger=$"{msg.timestamp_us/1e6:F2}s  {msg.acoustic_reason} {msg.imu_reason}";
            if(msg.model_running && msg.prediction!=null)
                prediction=$"{msg.timestamp_us/1e6:F2}s  score {msg.prediction.score:F3}   votes {msg.prediction.votes}/5   pant {msg.prediction.pant}";
        }
        Repaint();
    }
    void OnGUI() {
        EditorGUILayout.HelpBox("Research only • generated IMU + file PCM • no health inference",MessageType.Info);
        using(new EditorGUI.DisabledScope(client!=null)) {
            scene=EditorGUILayout.Popup("PCM scene",scene,Scenes);
            mode=EditorGUILayout.Popup("Mode",mode,Modes);
        }
        using(new EditorGUI.DisabledScope(!EditorApplication.isPlaying)) {
            if(GUILayout.Button(client==null?"Connect / new session":"Disconnect")) {
                if(client==null) StartRun(); else {StopRun();status="Cancelled";}
            }
        }
        EditorGUILayout.LabelField("Session", status);
        if(state==null) return;
        EditorGUILayout.LabelField("Last frame", $"{state.timestamp_us/1e6:F2} s  /  {state.mode} power");
        EditorGUILayout.LabelField("Last trigger",trigger);
        EditorGUILayout.LabelField("Post-motion", $"{state.remaining_ms} ms");
        EditorGUILayout.LabelField("CED", $"{state.ced_calls} calls  /  TCP {state.tcp_ms:F2} ms");
        EditorGUILayout.LabelField("Last prediction", prediction==""?"No model result":prediction);
        if(state.energy!=null) EditorGUILayout.LabelField("Provisional", $"{state.energy.provisional_mJ:F2} mJ");
        EditorGUILayout.SelectableLabel(logPath);
    }
}
#endif
