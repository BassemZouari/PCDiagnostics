function ProviderSmart {
# Read-only Windows IOCTL_STORAGE_QUERY_PROPERTY, NVMe standard log pages only.
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class PcNvmeRead {
 [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
 static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disposition, uint flags, IntPtr template);
 [DllImport("kernel32.dll", SetLastError=true)]
 static extern bool DeviceIoControl(SafeFileHandle h,uint code,byte[] input,uint inSize,[Out] byte[] output,uint outSize,out uint returned,IntPtr overlapped);
 static void Put(byte[] b,int at,uint n){Array.Copy(BitConverter.GetBytes(n),0,b,at,4);}
 public static byte[] Read(int disk, uint page) {
  if(disk<0 || disk>1024 || (page!=1 && page!=2))throw new ArgumentOutOfRangeException();
  using(var h=CreateFile(@"\\.\PhysicalDrive"+disk,0,3,IntPtr.Zero,3,0,IntPtr.Zero)){
   if(h.IsInvalid)throw new Win32Exception(Marshal.GetLastWin32Error());
   var input=new byte[560]; var output=new byte[560];
   Put(input,0,50); Put(input,8,3); Put(input,12,2); Put(input,16,page);
   Put(input,24,40); Put(input,28,512);
   uint got;
   if(!DeviceIoControl(h,0x2d1400,input,(uint)input.Length,output,(uint)output.Length,out got,IntPtr.Zero))throw new Win32Exception(Marshal.GetLastWin32Error());
   if(got<48 || BitConverter.ToUInt32(output,0)!=48 || BitConverter.ToUInt32(output,4)!=48 || BitConverter.ToUInt32(output,8)!=3 || BitConverter.ToUInt32(output,12)!=2)throw new InvalidOperationException("Invalid protocol response header");
   uint off=BitConverter.ToUInt32(output,24),len=BitConverter.ToUInt32(output,28);
   if(off<40 || len<512 || 8UL+off+512UL>got || 8UL+off+512UL>(ulong)output.Length)throw new InvalidOperationException("Invalid protocol response bounds");
   var data=new byte[512];Array.Copy(output,8+(int)off,data,0,512);return data;
  }
 }
}
'@
function U128([byte[]]$bytes,[int]$offset){
    $x=[Numerics.BigInteger]::new([byte[]]$bytes[$offset..($offset+15)],$true,$false)
    $x.ToString([Globalization.CultureInfo]::InvariantCulture)
}
$rows=@(foreach($disk in Get-Disk | Where-Object BusType -eq 'NVMe'){
    $row=[ordered]@{disk=$disk.Number;model=$disk.FriendlyName;health=$null;errorLog=$null;errors=@()}
    try{
        $b=[PcNvmeRead]::Read($disk.Number,2)
        $kelvin=[BitConverter]::ToUInt16($b,1)
        $row.health=[ordered]@{criticalWarning=[int]$b[0];temperatureC=if($kelvin){[math]::Round($kelvin-273.15,2)}else{$null};availableSparePercent=[int]$b[3];spareThresholdPercent=[int]$b[4];percentageUsed=[int]$b[5];dataUnitsRead=(U128 $b 32);dataUnitsWritten=(U128 $b 48);powerCycles=(U128 $b 112);powerOnHours=(U128 $b 128);unsafeShutdowns=(U128 $b 144);mediaErrors=(U128 $b 160);errorLogEntryCount=(U128 $b 176);warningTemperatureMinutes=[BitConverter]::ToUInt32($b,192);criticalTemperatureMinutes=[BitConverter]::ToUInt32($b,196)}
    }catch{$row.errors+= 'health: '+$_.Exception.GetBaseException().Message}
    try{
        $e=[PcNvmeRead]::Read($disk.Number,1)
        $entries=@(for($i=0;$i -lt 8;$i++){
            $off=$i*64;$count=[BitConverter]::ToUInt64($e,$off)
            if($count -ne 0){[pscustomobject]@{errorCount=$count.ToString();submissionQueueId=[BitConverter]::ToUInt16($e,$off+8);commandId=[BitConverter]::ToUInt16($e,$off+10);statusField=[BitConverter]::ToUInt16($e,$off+12);namespaceId=[BitConverter]::ToUInt32($e,$off+24)}}
        })
        $row.errorLog=[ordered]@{entries=$entries;maxEntriesRequested=8;note='Bounded first 512 bytes, not a complete log; raw status field, not interpreted.';populatedEntries=$entries.Count;coverage=if($entries.Count -eq 0 -and $row.health -and $row.health.errorLogEntryCount -ne '0'){'empty_despite_lifetime_errors'}elseif($entries.Count -eq 0){'no_populated_entries_returned'}else{'bounded_entries_returned'}}
    }catch{$row.errors+= 'error log: '+$_.Exception.GetBaseException().Message}
    [pscustomobject]$row
})
[pscustomobject]@{timestamp=[DateTimeOffset]::UtcNow.ToString('o');source='Windows IOCTL_STORAGE_QUERY_PROPERTY';disks=$rows;complete=($rows.Count -gt 0 -and @($rows|Where-Object {$_.errors.Count -gt 0 -or $null -eq $_.health -or ($_.health.errorLogEntryCount -ne '0' -and $_.errorLog.entries.Count -eq 0)}).Count -eq 0);note='Read-only standard NVMe health and bounded error-log query. Lifetime error count is not media-error count. Empty log with nonzero lifetime count is unresolved, not evidence of no errors. 128-bit counters are decimal strings.'}

}
