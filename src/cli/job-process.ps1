# Native Windows creation-time job assignment. No elevation or global process enumeration.
function Initialize-JobProcess {
    if('PcDiag.JobProcess' -as [type]){return}
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;
namespace PcDiag {
public sealed class JobProcess : IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct SA { public int size; public IntPtr sd; public int inherit; }
    [StructLayout(LayoutKind.Sequential)] struct BASIC {
        public long perProcess, perJob; public uint flags;
        public UIntPtr minWorking, maxWorking; public uint activeLimit;
        public UIntPtr affinity; public uint priority, scheduling;
    }
    [StructLayout(LayoutKind.Sequential)] struct IO { public ulong a,b,c,d,e,f; }
    [StructLayout(LayoutKind.Sequential)] struct EXTENDED {
        public BASIC basic; public IO io;
        public UIntPtr processMemory,jobMemory,peakProcess,peakJob;
    }
    [StructLayout(LayoutKind.Sequential)] struct ACCOUNTING {
        public long user,kernel,periodUser,periodKernel;
        public uint faults,total,active,terminated;
    }
    [StructLayout(LayoutKind.Sequential)] struct STARTUP {
        public int cb; public IntPtr reserved,desktop,title;
        public int x,y,xSize,ySize,xChars,yChars,fill,flags;
        public short show,reservedSize; public IntPtr reserved2,input,output,error;
    }
    [StructLayout(LayoutKind.Sequential)] struct STARTUPEX { public STARTUP startup; public IntPtr attributes; }
    [StructLayout(LayoutKind.Sequential)] struct PI { public IntPtr process,thread; public uint pid,tid; }
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr sa,string name);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int cls,ref EXTENDED info,uint size);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool QueryInformationJobObject(IntPtr job,int cls,out ACCOUNTING info,uint size,IntPtr returned);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool TerminateJobObject(IntPtr job,uint code);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool CreatePipe(out IntPtr read,out IntPtr write,ref SA sa,uint size);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetHandleInformation(IntPtr handle,uint mask,uint flags);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool InitializeProcThreadAttributeList(IntPtr list,int count,int flags,ref IntPtr size);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool UpdateProcThreadAttribute(IntPtr list,uint flags,IntPtr attribute,IntPtr value,IntPtr size,IntPtr prev,IntPtr returned);
    [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool CreateProcessW(string app,StringBuilder cmd,IntPtr processSA,IntPtr threadSA,bool inherit,uint flags,IntPtr env,string cwd,ref STARTUPEX startup,out PI pi);
    [DllImport("kernel32.dll",SetLastError=true)] static extern uint WaitForSingleObject(IntPtr handle,uint ms);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetExitCodeProcess(IntPtr handle,out uint code);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool CloseHandle(IntPtr handle);
    private IntPtr job,process;
    public uint Id {get; private set;}
    public StreamReader StandardOutput {get; private set;}
    public StreamReader StandardError {get; private set;}
    static void Check(bool ok,string operation) { if(!ok) throw new Win32Exception(Marshal.GetLastWin32Error(),operation); }
    static void Close(ref IntPtr h) { if(h!=IntPtr.Zero){CloseHandle(h);h=IntPtr.Zero;} }
    static string Quote(string arg) {
        var b=new StringBuilder(); b.Append('"'); int slash=0;
        foreach(char c in arg){
            if(c=='\\'){slash++;continue;}
            if(c=='"'){b.Append('\\',slash*2+1);b.Append('"');}
            else {b.Append('\\',slash);b.Append(c);}
            slash=0;
        }
        b.Append('\\',slash*2);b.Append('"');return b.ToString();
    }
    static StreamReader Reader(ref IntPtr handle) {
        var safe=new SafeFileHandle(handle,true);handle=IntPtr.Zero;
        try { return new StreamReader(new FileStream(safe,FileAccess.Read,4096,false),new UTF8Encoding(false,true),false,4096); }
        catch {safe.Dispose();throw;}
    }
    public static JobProcess Start(string exe,string[] args) {
        if(!Path.IsPathFullyQualified(exe))throw new ArgumentException("Absolute executable required");
        var result=new JobProcess();
        IntPtr or=IntPtr.Zero,ow=IntPtr.Zero,er=IntPtr.Zero,ew=IntPtr.Zero,ir=IntPtr.Zero,iw=IntPtr.Zero;
        IntPtr list=IntPtr.Zero,handles=IntPtr.Zero,jobs=IntPtr.Zero;bool initialized=false;PI pi=new PI();
        try {
            result.job=CreateJobObject(IntPtr.Zero,null);
            Check(result.job!=IntPtr.Zero,"CreateJobObject");
            var limits=new EXTENDED();limits.basic.flags=0x2000; // KILL_ON_JOB_CLOSE, no breakaway
            Check(SetInformationJobObject(result.job,9,ref limits,(uint)Marshal.SizeOf<EXTENDED>()),"SetInformationJobObject");
            var sa=new SA{size=Marshal.SizeOf<SA>(),inherit=1};
            Check(CreatePipe(out or,out ow,ref sa,0),"stdout pipe");
            Check(CreatePipe(out er,out ew,ref sa,0),"stderr pipe");
            Check(CreatePipe(out ir,out iw,ref sa,0),"stdin pipe");
            Check(SetHandleInformation(or,1,0),"stdout inheritance");
            Check(SetHandleInformation(er,1,0),"stderr inheritance");
            Close(ref iw); // child stdin immediately sees EOF
            IntPtr size=IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero,2,0,ref size);
            if(size.ToInt64()<=0)throw new Win32Exception(Marshal.GetLastWin32Error(),"Attribute list sizing");
            list=Marshal.AllocHGlobal(size);
            Check(InitializeProcThreadAttributeList(list,2,0,ref size),"Attribute list");initialized=true;
            handles=Marshal.AllocHGlobal(IntPtr.Size*3);Marshal.WriteIntPtr(handles,0,ir);Marshal.WriteIntPtr(handles,IntPtr.Size,ow);Marshal.WriteIntPtr(handles,IntPtr.Size*2,ew);
            jobs=Marshal.AllocHGlobal(IntPtr.Size);Marshal.WriteIntPtr(jobs,result.job);
            Check(UpdateProcThreadAttribute(list,0,(IntPtr)0x20002,handles,(IntPtr)(IntPtr.Size*3),IntPtr.Zero,IntPtr.Zero),"HANDLE_LIST");
            Check(UpdateProcThreadAttribute(list,0,(IntPtr)0x2000D,jobs,(IntPtr)IntPtr.Size,IntPtr.Zero,IntPtr.Zero),"JOB_LIST");
            var startup=new STARTUPEX{startup=new STARTUP{cb=Marshal.SizeOf<STARTUPEX>(),flags=0x100,input=ir,output=ow,error=ew},attributes=list};
            var cmd=new StringBuilder(Quote(exe));foreach(string arg in args)cmd.Append(' ').Append(Quote(arg));
            Check(CreateProcessW(exe,cmd,IntPtr.Zero,IntPtr.Zero,true,0x08080000,IntPtr.Zero,null,ref startup,out pi),"CreateProcessW with job");
            result.process=pi.process;pi.process=IntPtr.Zero;result.Id=pi.pid;
            Close(ref ow);Close(ref ew);Close(ref ir);
            result.StandardOutput=Reader(ref or);result.StandardError=Reader(ref er);
            return result;
        }catch {result.Dispose();throw;}
        finally {
            Close(ref pi.thread);Close(ref pi.process);Close(ref or);Close(ref ow);Close(ref er);Close(ref ew);Close(ref ir);Close(ref iw);
            if(initialized)DeleteProcThreadAttributeList(list);
            if(list!=IntPtr.Zero)Marshal.FreeHGlobal(list);
            if(handles!=IntPtr.Zero)Marshal.FreeHGlobal(handles);
            if(jobs!=IntPtr.Zero)Marshal.FreeHGlobal(jobs);
        }
    }
    public bool HasExited {
        get {uint status=WaitForSingleObject(process,0);if(status==0)return true;if(status==258)return false;throw new Win32Exception(Marshal.GetLastWin32Error(),"WaitForSingleObject");}
    }
    public int ExitCode { get { if(!HasExited)throw new InvalidOperationException("Worker still running");uint code;Check(GetExitCodeProcess(process,out code),"GetExitCodeProcess");return unchecked((int)code); } }
    public uint ActiveProcesses {
        get {ACCOUNTING info;Check(QueryInformationJobObject(job,1,out info,(uint)Marshal.SizeOf<ACCOUNTING>(),IntPtr.Zero),"Query job accounting");return info.active;}
    }
    public bool StopAndVerify(int ms) {
        if(ActiveProcesses==0)return true;
        Check(TerminateJobObject(job,1),"TerminateJobObject");
        var clock=Stopwatch.StartNew();
        do { if(ActiveProcesses==0)return true;Thread.Sleep(10); }while(clock.ElapsedMilliseconds<ms);
        return ActiveProcesses==0;
    }
    public void Dispose() {
        // Close the non-inherited job first, unblocking reads from terminated descendants.
        Close(ref job);Close(ref process);
        StandardOutput?.Dispose();StandardError?.Dispose();
    }
}
}
'@
}
