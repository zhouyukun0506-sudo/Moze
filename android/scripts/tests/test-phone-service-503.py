#!/usr/bin/env python3
"""Run the real service, radio and coroutine supervisor against host-only Android fakes.

No ADB, app, credentials, network connections or personal files. Deadlines here
detect deadlocks; they are not measurements of phone, Wi-Fi or Doze performance.
"""
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

ANDROID = Path(__file__).resolve().parents[2]
SRC = ANDROID / 'app/src/main/java/com/openmausbot/android'
GRADLE = Path(os.environ.get('GRADLE_USER_HOME', Path.home() / '.gradle'))
VERSION = re.search(r'gradle-([0-9.]+)-(?:bin|all)\.zip',
                    (ANDROID / 'gradle/wrapper/gradle-wrapper.properties').read_text())[1]
LIB = next(GRADLE.glob(f'wrapper/dists/*/*/gradle-{VERSION}/lib'))
JARS = os.pathsep.join(str(next(LIB.glob(p))) for p in
                       ['kotlin-stdlib-[0-9]*.jar', 'kotlinx-coroutines-core-jvm-*.jar'])
SOURCES = ['PhoneCollaborationService', 'PhoneCollaborationRadio', 'PhoneCollaborationTransportPolicy',
           'PhoneCollaborationPolicy', 'PhoneWorkspaceSnapshot']
STUBS = {
    'Resource': 'package android; object R { object drawable { const val stat_notify_sync = 1 } }',
    'Info': 'package android.content.pm; object ServiceInfo { const val FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE=1 }',
    'Log': '''package android.util
object Log {
    fun w(tag:String, text:String): Unit = error(text)
    fun e(tag:String, text:String, err:Exception): Unit = throw err
}''',
    'Content': '''package android.content
open class Context {
    companion object { const val RECEIVER_NOT_EXPORTED = 1 }
    val applicationContext get() = this
    val services = mutableMapOf<Class<*>,Any>()
    var receiver: BroadcastReceiver? = null
    fun <T> getSystemService(type:Class<T>):T? = type.cast(services[type])
    fun registerReceiver(r:BroadcastReceiver, f:IntentFilter, flags:Int=0) { receiver=r }
    fun unregisterReceiver(r:BroadcastReceiver) { check(receiver===r); receiver=null }
}
class Intent(val action:String?=null) {
    constructor(c:Context, t:Class<*>) : this()
    fun setAction(action:String)=Intent(action)
    companion object { const val ACTION_SCREEN_ON="on"; const val ACTION_SCREEN_OFF="off" }
}
class IntentFilter { fun addAction(action:String) {} }
abstract class BroadcastReceiver { abstract fun onReceive(context:Context, intent:Intent) }''',
    'Service': '''package android.app
import android.content.*
open class Service:Context() {
    companion object { const val START_NOT_STICKY=2; const val STOP_FOREGROUND_REMOVE=1 }
    open fun onCreate() {}
    open fun onDestroy() {}
    open fun onBind(intent:Intent?): Any? = null
    open fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int=0
    fun startForeground(id:Int,n:Notification,t:Int=0) {}
    fun stopForeground(flag:Int) {}
    fun stopSelfResult(n:Int)=true
}
object PendingIntent {
    const val FLAG_IMMUTABLE=1; const val FLAG_UPDATE_CURRENT=2
    fun getService(c:Context,id:Int,i:Intent,flags:Int)=Unit
}
class Notification {
    companion object { const val VISIBILITY_PRIVATE = 0 }
    class Action { class Builder(icon:Any?,text:String,stop:Unit) { fun build()=Action() } }
    class Builder(c:Context,channel:String) {
        fun setSmallIcon(i:Int)=this; fun setContentTitle(s:String)=this; fun setContentText(s:String)=this
        fun setOngoing(v:Boolean)=this; fun setVisibility(i:Int)=this; fun setOnlyAlertOnce(v:Boolean)=this
        fun setShowWhen(v:Boolean)=this; fun addAction(a:Action)=this; fun build()=Notification()
    }
}
class NotificationChannel(val id:String,val name:String,val importance:Int)
class NotificationManager {
    companion object { const val IMPORTANCE_NONE=0; const val IMPORTANCE_LOW=2 }
    fun areNotificationsEnabled()=true
    fun getNotificationChannel(id:String):NotificationChannel?=NotificationChannel(id,id,2)
    fun createNotificationChannel(c:NotificationChannel) {}
}''',
    'OS': '''package android.os
object Build { object VERSION { var SDK_INT=33 } }
object SystemClock { @Volatile var tick=100L; fun elapsedRealtime()=tick }
class PowerManager {
    companion object { const val ACTION_DEVICE_IDLE_MODE_CHANGED="idle"; const val ACTION_POWER_SAVE_MODE_CHANGED="save" }
    @Volatile var isInteractive=true
    @Volatile var isPowerSaveMode=false
    @Volatile var isDeviceIdleMode=false
}
object Looper { fun getMainLooper()=Unit }
class Handler(l:Unit) {
    companion object { val tasks = java.util.concurrent.ConcurrentHashMap<Runnable,Long>() }
    fun removeCallbacks(r:Runnable) { tasks.remove(r) }
    fun postDelayed(r:Runnable,t:Long):Boolean { tasks[r]=t; return true }
}''',
    'Wifi': '''package android.net.wifi
class WifiManager {
    companion object { const val WIFI_MODE_FULL=1; const val WIFI_MODE_FULL_HIGH_PERF=3; const val WIFI_MODE_FULL_LOW_LATENCY=4 }
    @Volatile var mode=0
    fun createWifiLock(kind:Int,tag:String)=WifiLock(kind)
    inner class WifiLock(val kind:Int) {
        var isHeld=false
        fun setReferenceCounted(v:Boolean) { check(!v) }
        fun acquire() { check(!isHeld && mode==0); mode=kind; isHeld=true }
        fun release() { check(isHeld && mode==kind); mode=0; isHeld=false }
    }
}''',
    'Network': '''package android.net
data class Network(val id:String)
class NetworkCapabilities(val wifi:Boolean=true,val suspended:Boolean=false) {
    companion object { const val TRANSPORT_WIFI=1; const val TRANSPORT_CELLULAR=0
        const val NET_CAPABILITY_NOT_SUSPENDED=21; const val NET_CAPABILITY_NOT_VPN=15 }
    fun hasTransport(t:Int)=t==TRANSPORT_WIFI
    fun hasCapability(c:Int)=if(c==NET_CAPABILITY_NOT_VPN) wifi else !suspended
}
class LinkAddress(val address:java.net.InetAddress)
class LinkProperties(val interfaceName:String?, val linkAddresses:List<LinkAddress> = emptyList())
class NetworkRequest { class Builder {
    fun addTransportType(t:Int)=this; fun addCapability(c:Int)=this; fun build()=NetworkRequest()
} }
class ConnectivityManager {
    val activeNetwork=Network("VPN")
    @Volatile var allNetworks=arrayOf(activeNetwork)
    var observer: NetworkCallback?=null
    fun getNetworkCapabilities(n:Network):NetworkCapabilities? =
        if (n !in allNetworks) null else NetworkCapabilities(n!=activeNetwork)
    fun registerNetworkCallback(r:NetworkRequest,c:NetworkCallback) { observer=c }
    fun registerDefaultNetworkCallback(c:NetworkCallback) { error("unexpected fallback") }
    fun unregisterNetworkCallback(c:NetworkCallback) { check(observer===c); observer=null }
    open class NetworkCallback {
        open fun onAvailable(network:Network) {}
        open fun onLost(network:Network) {}
        open fun onBlockedStatusChanged(network:Network,isBlocked:Boolean) {}
        open fun onCapabilitiesChanged(network:Network,caps:NetworkCapabilities) {}
        open fun onLinkPropertiesChanged(network:Network,properties:LinkProperties) {}
    }
}''',
    'Domains': '''package com.openmausbot.android.feature.flutter
import android.content.Context
internal class MozePhoneRelayDomains(c:Context,g:String?,e:()->Long) {
    init { check(g!=null) }
    fun close() {}
    fun awaitProgressChange(body:Map<String,Any?>) { check(body["threadId"]=="thread") }
    fun execute(kind:String,body:Map<*,*>,rid:String,guard:()->Unit,row:Map<String,Any>?=null):Map<String,Any> {
        guard(); check(row?.get("id")=="thread"); return mapOf("ok" to true)
    }
}
internal class PhoneRelayFiles(val epoch:()->Long,val approved:(String,String,String,Map<*,*>)->Boolean) {
    fun close() {}
    fun execute(c:Context,id:String,r:String,k:String,b:Map<*,*>):Map<String,Any> = error("unexpected file access")
}''',
    'Fixture': '''package com.openmausbot.android
import android.app.NotificationManager
import android.content.*
import android.net.*
import android.net.wifi.WifiManager
import android.os.*
import java.util.concurrent.*
import java.util.UUID

internal class PhoneRelayPaused:Exception()
internal class PhoneRelayUnauthorized:Exception()
private val grant = PhoneCollaborationGrant("Mac","Phone",1,UUID.randomUUID().toString(),
    1,1,0,1,listOf("chat"),ByteArray(32))
private val attempts=LinkedBlockingQueue<Network>()
private val waiting=LinkedBlockingQueue<Gate>()
private val results=LinkedBlockingQueue<String>()
private val published=LinkedBlockingQueue<Network>()
private val slowIndex=CountDownLatch(1)
private val rejectLate=CountDownLatch(1)
private val revoked=CountDownLatch(1)
private class Gate(val network:Network) {
    val release=LinkedBlockingQueue<String>()
    val ended=CountDownLatch(1)
}
private fun <T:Any> BlockingQueue<T>.next(seconds:Long=3):T =
    checkNotNull(poll(seconds, TimeUnit.SECONDS)) { "missing expected event" }

internal object PhoneCollaboration {
    @Volatile var alive=true
    @Volatile var stop:(()->Unit)?=null
    fun running()=if(alive) listOf(grant) else emptyList()
    fun observeStop(g:PhoneCollaborationGrant, block:()->Unit):Boolean { stop=block; return true }
    fun releaseTransport(f:()->Unit) { f() }
    fun stale(c:Context,g:PhoneCollaborationGrant,erase:Boolean) {
        if (alive) { alive=false; stop?.invoke(); revoked.countDown() }
    }
    fun stopped(c:Context,g:List<PhoneCollaborationGrant>) { if (g.isNotEmpty()) pauseAll(c) }
    fun pauseAll(c:Context)=stale(c,grant,false)
    fun current(g:PhoneCollaborationGrant)=alive && g===grant
    fun left(c:Context,g:PhoneCollaborationGrant)=if(current(g)) 120_000L else 0L
    fun offline(g:PhoneCollaborationGrant) {}
    fun seen(g:PhoneCollaborationGrant, live:()->Boolean) { check(live() && current(g)) }
    fun terminalRead(id:String?):Map<String,Any> = error("unexpected terminal")
}
internal object PhoneWorkspaceRelay { fun grantBinding(c:Context,id:String,p:String,t:Long)=ByteArray(32) }
internal object PhoneWorkspaceShare {
    fun publishGranted(c:Context,g:PhoneCollaborationGrant,n:Network,epoch:()->Long) {
        epoch(); published.add(n)
        check(slowIndex.await(20,TimeUnit.SECONDS))
        epoch()
    }
    fun visibleRows(c:Context,g:PhoneCollaborationGrant,epoch:()->Long):List<Map<String,Any>> {
        epoch(); return listOf(mapOf("kind" to "thread","id" to "thread","botId" to "bot"))
    }
}
internal class PhoneRelayPipe(val g:PhoneCollaborationGrant,val left:()->Long,val net:Network) {
    val legacyMode=false
    var first=true
    fun retireSession():()->Unit = { /* An OS socket stuck in read intentionally ignores disconnect. */ }
    fun poll(c:Context,id:String,epoch:()->Long,wait:Int):Map<String,Any?> {
        epoch()
        if(first) {
            first=false; check(wait==0); attempts.add(net)
            return mapOf("request" to null)
        }
        check(wait==10_000)
        val gate=Gate(net); waiting.put(gate)
        try {
            val rid=gate.release.next(20)
            if (rid=="late") {
                if (runCatching { epoch() }.isFailure) rejectLate.countDown()
                throw PhoneRelayUnauthorized()
            }
            return mapOf("request" to mapOf("kind" to if(rid=="cursor") "chat.progress" else "chat.read","id" to rid))
        } finally { gate.ended.countDown() }
    }
    fun confirm(c:Context,id:String,r:String,epoch:()->Long):Boolean { epoch(); return true }
    fun takeConfirmed(c:Context,id:String,r:String,k:String,epoch:()->Long)=mapOf("botId" to "bot","threadId" to "thread")
    fun checkExecuting(c:Context,id:String,r:String,epoch:()->Long) { epoch() }
    fun pulse(c:Context,id:String,r:String,epoch:()->Long) { epoch() }
    fun rememberResult(c:Context,id:String,r:String,response:Map<*,*>,epoch:()->Long) { check(response["ok"]==true); epoch() }
    fun finish(c:Context,id:String,r:String,status:String,body:Map<*,*>,epoch:()->Long) {
        epoch(); check(status=="ok"); results.add(r)
    }
}

fun main() {
    val svc=PhoneCollaborationService()
    val networks=ConnectivityManager()
    val wifi=WifiManager()
    val power=PowerManager()
    for(service in listOf(networks,wifi,power,NotificationManager())) svc.services[service.javaClass]=service
    val a=Network("wlan0.1"); val b=Network("wlan0.2")
    check(PhoneCollaborationService.wifi(svc)==null)
    networks.allNetworks=arrayOf(networks.activeNetwork,a)
    check(PhoneCollaborationService.wifi(svc)==a)
    svc.onCreate(); svc.onStartCommand(null,0,1)
    val cb=checkNotNull(networks.observer)
    fun next(net:Network):Gate {
        check(attempts.next()==net)
        return waiting.next().also { check(it.network==net) }
    }
    fun Gate.request(id:String):Gate {
        release.add(id); check(results.next()==id)
        return waiting.next().also { check(it.network==network) }
    }
    fun screen(lit:Boolean) {
        power.isInteractive=lit
        svc.receiver!!.onReceive(svc,Intent(if(lit) Intent.ACTION_SCREEN_ON else Intent.ACTION_SCREEN_OFF))
    }
    try {
        var held=next(a)
        check(published.next()==a && wifi.mode==0)
        held=held.request("cursor")
        check(wifi.mode==0)
        held=held.request("awake")
        check(wifi.mode==WifiManager.WIFI_MODE_FULL_LOW_LATENCY)
        println("PASS physical WLAN under VPN, zero-wait probe then 10s poll, slow sidebar cannot block chat, passive cursor takes no lock")
        screen(false)
        check(wifi.mode==WifiManager.WIFI_MODE_FULL_HIGH_PERF && Handler.tasks.values.single()==12_000L)
        SystemClock.tick+=12_000
        held=held.request("screen-off")
        check(wifi.mode==0 && Handler.tasks.isEmpty())
        screen(true)
        check(wifi.mode==WifiManager.WIFI_MODE_FULL_LOW_LATENCY)
        power.isPowerSaveMode=true; svc.receiver!!.onReceive(svc,Intent("save"))
        check(wifi.mode==0)
        power.isPowerSaveMode=false; svc.receiver!!.onReceive(svc,Intent("save"))
        check(wifi.mode!=0)
        println("PASS service screen transition, lock-screen timeout despite further requests, saver release")
        networks.allNetworks=arrayOf(networks.activeNetwork)
        cb.onLost(a)
        check(wifi.mode==0)
        networks.allNetworks=arrayOf(networks.activeNetwork,b)
        cb.onAvailable(b)
        var fresh=next(b)
        check(held.ended.count==1L)
        held.release.add("late"); check(rejectLate.await(2,TimeUnit.SECONDS))
        check(published.next()==b); slowIndex.countDown()
        fresh=fresh.request("new"); check(wifi.mode!=0 && PhoneCollaboration.alive)
        println("PASS Wi-Fi handoff before old read returns, late unauthorized response cannot retire successor")
        cb.onBlockedStatusChanged(b,true); check(wifi.mode==0)
        cb.onBlockedStatusChanged(b,false)
        val restored=next(b)
        fresh.release.add("late")
        check(published.next()==b)
        check(published.next(11)==b && restored.ended.count==1L)
        println("PASS block/unblock resumes; independent sidebar renewal before 15s TTL with socket still parked")
        val retiring=restored.request("resume")
        check(wifi.mode!=0)
        PhoneCollaboration.pauseAll(svc)
        check(revoked.count==0L && wifi.mode==0 && Handler.tasks.isEmpty())
        retiring.release.add("late"); check(retiring.ended.await(2,TimeUnit.SECONDS))
        check(results.isEmpty() && attempts.isEmpty())
        println("PASS revoke releases radio immediately and rejects late jobs")
    } finally {
        slowIndex.countDown()
        svc.onDestroy()
        check(networks.observer==null && svc.receiver==null && Handler.tasks.isEmpty())
    }
}
''',
}

with TemporaryDirectory(prefix='moze503-service-') as tmp:
    out = Path(tmp)
    for name, body in STUBS.items():
        (out / f'{name}.kt').write_text(body)
    subprocess.run(['java', '-Xmx512m', '-cp', str(LIB / '*'),
                    'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect',
                    '-cp', JARS, '-d', str(out),
                    *(str(SRC / f'{name}.kt') for name in SOURCES),
                    *map(str, out.glob('*.kt'))], check=True, timeout=90)
    subprocess.run(['java', '-cp', str(LIB / '*') + os.pathsep + tmp,
                    'com.openmausbot.android.FixtureKt'], check=True, timeout=35)
