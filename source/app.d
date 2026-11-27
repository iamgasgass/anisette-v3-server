import core.time;
import core.memory;

import std.algorithm.searching;
import std.array;
import std.base64;
import std.digest;
import file = std.file;
import std.format;
import std.getopt;
import std.json;
import std.math;
import std.net.curl;
import std.parallelism;
import process = std.process;
import std.path;
import std.uni;
import std.uuid;
import std.zip;

import vibe.core.core;
import vibe.http.websockets;
import vibe.http.server;
import vibe.http.router;
import vibe.stream.tls;
import vibe.web.web;

import slf4d;
import slf4d: Logger;
import slf4d.default_provider;

import provision;
import provision.androidlibrary;

__gshared string libraryPath;
__gshared string provisioningPath;

enum brandingCode = format!"anisette-v3-server v%s"(provisionVersion);
__gshared string clientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
enum dsId = -2;

__gshared ADI v1Adi;
__gshared Device v1Device;

__gshared Duration timeout;

int main(string[] args) {
	debug {
		configureLoggingProvider(new shared DefaultProvider(true, Levels.DEBUG));
	} else {
		configureLoggingProvider(new shared DefaultProvider(true, Levels.INFO));
	}

	Logger log = getLogger();
	log.info(brandingCode);
	string hostname = "0.0.0.0";
	ushort port = 6969;

	string configurationPath = expandTilde("~/.config/anisette-v3");

	string certificateChainPath = null;
	string privateKeyPath = null;

	long timeoutMsecs = 3000;

	bool skipServerStartup = false;

	auto helpInformation = getopt(
		args,
		"n|host", format!"The hostname to bind to (default: %s)"(hostname), &hostname,
		"p|port", format!"The port to bind to (default: %s)"(port), &port,
		"a|adi-path", format!"Where the provisioning information should be stored on the computer for anisette-v1 backwards compat (default: %s)"(configurationPath), &configurationPath,
		"timeout", format!"Timeout duration for Anisette V3 in milliseconds (default: %d)"(timeoutMsecs), &timeoutMsecs,
		"private-key", "Path to the PEM-formatted private key file for HTTPS support (requires --cert-chain)", &privateKeyPath,
		"cert-chain", "Path to the PEM-formatted certificate chain file for HTTPS support (requires --private-key)", &certificateChainPath,
		"skip-server-startup", "If provided the server will skip HTTP binding and instead execute only initial configuration (if needed).", &skipServerStartup,
	);

	timeout = dur!"msecs"(timeoutMsecs);

	if ((certificateChainPath && !privateKeyPath) || (!certificateChainPath && privateKeyPath)) {
		log.error("--certificate-chain and --private-key must both be specified for HTTPS support (they can be both be in the same file though).");
		return 1;
	}

	if (helpInformation.helpWanted) {
		defaultGetoptPrinter("anisette-server with v3 support", helpInformation.options);
		return 0;
	}

	if (!file.exists(configurationPath)) {
		file.mkdirRecurse(configurationPath);
	}

	libraryPath = configurationPath.buildPath("lib");

	string runtimePath = process.environment.get("RUNTIME_DIRECTORY", process.environment.get("XDG_RUNTIME_DIR", file.getcwd()))
		.buildPath("anisette-v3");

	provisioningPath = runtimePath.buildPath("provisioning");

	auto coreADIPath = libraryPath.buildPath("libCoreADI.so");
	auto SSCPath = libraryPath.buildPath("libstoreservicescore.so");

	if (!(file.exists(coreADIPath) && file.exists(SSCPath))) {
		auto http = HTTP();
		log.info("Downloading libraries from Apple servers...");
		auto apkData = get!(HTTP, ubyte)("https://apps.mzstatic.com/content/android-apple-music-apk/applemusic.apk", http);
		log.info("Done !");
		auto apk = new ZipArchive(apkData);
		auto dir = apk.directory();

		if (!file.exists(libraryPath)) {
			file.mkdirRecurse(libraryPath);
		}

		version (X86_64) {
			enum string architectureIdentifier = "x86_64";
		} else version (X86) {
			enum string architectureIdentifier = "x86";
		} else version (AArch64) {
			enum string architectureIdentifier = "arm64-v8a";
		} else version (ARM) {
			enum string architectureIdentifier = "armeabi-v7a";
		} else {
			static assert(false, "Architecture not supported :(");
		}

		file.write(coreADIPath, apk.expand(dir["lib/" ~ architectureIdentifier ~ "/libCoreADI.so"]));
		file.write(SSCPath, apk.expand(dir["lib/" ~ architectureIdentifier ~ "/libstoreservicescore.so"]));
	}

	// Initializing ADI and machine if it has not already been made.
	v1Device = new Device(configurationPath.buildPath("device.json"));
	v1Adi = new ADI(libraryPath);
	v1Adi.provisioningPath = configurationPath;

	if (!v1Device.initialized) {
		log.info("Creating machine... ");

		import std.random;
		import std.range;
		v1Device.serverFriendlyDescription = clientInfo;
		v1Device.uniqueDeviceIdentifier = randomUUID().toString().toUpper();
		v1Device.adiIdentifier = (cast(ubyte[]) rndGen.take(2).array()).toHexString().toLower();
		// Same shape as a real Mac (and ani.jkcoxson.com): LU is the Base64 of the device id.
		v1Device.localUserUUID = Base64.encode(cast(const(ubyte)[]) v1Device.uniqueDeviceIdentifier).idup;

		log.info("Machine creation done!");
	}

	v1Adi.identifier = v1Device.adiIdentifier;
	if (!v1Adi.isMachineProvisioned(dsId)) {
		log.info("Machine requires provisioning... ");

		try {
			provisionV1Machine();
		} catch (Throwable t) {
			log.errorF!"Startup provisioning failed: %s"(t.toString());
		}
	}

	if (skipServerStartup) {
		log.info("Configuration complete, shutting down.");
		return 0;
	}

	// Create the router that will map the incoming requests to request handlers
	auto router = new URLRouter();
	// Register SampleService as a web service
	router.registerWebInterface(new AnisetteService());

	// Start up the HTTP server.
	auto settings = new HTTPServerSettings;
	settings.port = port;
	settings.bindAddresses = [hostname];
	settings.sessionStore = new MemorySessionStore;
	if (certificateChainPath) {
		settings.tlsContext = createTLSContext(TLSContextKind.server);
		settings.tlsContext.useCertificateChainFile(certificateChainPath);
		settings.tlsContext.usePrivateKeyFile(privateKeyPath);
	}

	auto listener = listenHTTP(settings, router);

	return runApplication(&args);
}

class AnisetteService {
	@method(HTTPMethod.GET)
	@path("/")
	void handleV1Request(HTTPServerRequest req, HTTPServerResponse res) {
		import std.datetime.systime;
		import std.datetime.timezone;
		import core.time;
		auto log = getLogger();
		log.info("[<<] anisette-v1 request");
		auto time = Clock.currTime();

		if (!v1Adi.isMachineProvisioned(dsId)) {
			try {
				provisionV1Machine();
			} catch (Throwable t) {
				log.errorF!"v1 provisioning failed: %s"(t.toString());
				res.statusCode = 503;
				res.writeBody(t.msg, "text/plain");
				return;
			}
		}
		
		auto otp = v1Adi.requestOTP(dsId);

		import std.conv;
		import std.json;

		JSONValue responseJson = [
			"X-Apple-I-Client-Time": time.toISOExtString.split('.')[0] ~ "Z",
			"X-Apple-I-MD":  Base64.encode(otp.oneTimePassword),
			"X-Apple-I-MD-M": Base64.encode(otp.machineIdentifier),
			"X-Apple-I-MD-RINFO": v1RoutingInfo,
			"X-Apple-I-MD-LU": v1Device.localUserUUID,
			"X-Apple-I-SRL-NO": "0",
			"X-MMe-Client-Info": v1Device.serverFriendlyDescription,
			"X-Apple-I-TimeZone": time.timezone.dstName,
			"X-Apple-Locale": "en_US",
			"X-Mme-Device-Id": v1Device.uniqueDeviceIdentifier,
		];

		res.headers["Implementation-Version"] = brandingCode;
		res.writeBody(responseJson.toString(JSONOptions.doNotEscapeSlashes), "application/json");
		log.infoF!"[>>] 200 OK %s"(responseJson);
	}

	@method(HTTPMethod.GET)
	@path("/v3/client_info")
	void getClientInfo(HTTPServerRequest req, HTTPServerResponse res) {
		auto log = getLogger();
		log.info("[<<] anisette-v3 /v3/client_info");
		JSONValue responseJson = [
			"client_info": clientInfo,
			"user_agent": gsaUserAgent
		];

		res.headers["Implementation-Version"] = brandingCode;
		res.writeBody(responseJson.toString(JSONOptions.doNotEscapeSlashes), "application/json");
	}

	@method(HTTPMethod.POST)
	@path("/v3/get_headers")
	void getHeaders(HTTPServerRequest req, HTTPServerResponse res) {
		auto log = getLogger();
		log.info("[<<] anisette-v3 /v3/get_headers");
		string identifier = "(null)";
		string tmpProvisioningPath;
		try {
			import std.uuid;
			auto json = req.json();
			ubyte[] identifierBytes = Base64.decode(json["identifier"].to!string());
			ubyte[] adi_pb = Base64.decode(json["adi_pb"].to!string());
			identifier = UUID(identifierBytes[0..16]).toString();
			tmpProvisioningPath = provisioningPath.buildPath(identifier);

			if (file.exists(tmpProvisioningPath)) {
				file.rmdirRecurse(tmpProvisioningPath);
			}

			file.mkdirRecurse(tmpProvisioningPath);
			file.write(tmpProvisioningPath.buildPath("adi.pb"), adi_pb);

			GC.disable(); // garbage collector can deallocate ADI parts since it can't find the pointers.
			scope(exit) {
				GC.enable();
				GC.collect();
			}

			scope ADI adi = makeGarbageCollectedADI(libraryPath);
			adi.provisioningPath = tmpProvisioningPath;
			adi.identifier = identifier.toUpper()[0..16];

			auto otp = adi.requestOTP(dsId);
			file.rmdirRecurse(tmpProvisioningPath);

			JSONValue response = [ // Provision does no longer have a concept of 'request headers'
				"result": "Headers",
				"X-Apple-I-MD":  Base64.encode(otp.oneTimePassword),
				"X-Apple-I-MD-M": Base64.encode(otp.machineIdentifier),
				"X-Apple-I-MD-RINFO": "17106176",
			];
			res.headers["Implementation-Version"] = brandingCode;
			res.writeBody(response.toString(JSONOptions.doNotEscapeSlashes), "application/json");
			log.info("[>>] anisette-v3 /v3/get_headers OK.");
		} catch (Throwable t) {
			JSONValue error = [
				"result": "GetHeadersError",
				"message": typeid(t).name ~ ": " ~ t.msg
			];
			res.headers["Implementation-Version"] = brandingCode;
			log.info("[>>] anisette-v3 /v3/get_headers error.");
			res.writeBody(error.toString(JSONOptions.doNotEscapeSlashes), "application/json");
		} finally {
			if (file.exists(tmpProvisioningPath)) {
				file.rmdirRecurse(tmpProvisioningPath);
			}
		}
	}

	@method(HTTPMethod.GET)
	@path("/v3/provisioning_session")
	void provisionSession(scope WebSocket socket) {
		auto log = getLogger();
		scope(exit) socket.close();

		auto requestUUID = randomUUID().toString(); // Assign a random UUID to the request to make it easier to track.
		log.infoF!"[<< %s] anisette-v3 /v3/provisionSession connected."(requestUUID);

		JSONValue giveIdentifier = [
			"result": "GiveIdentifier"
		];
		socket.send(giveIdentifier.toString(JSONOptions.doNotEscapeSlashes));

		log.infoF!"[>> %s] Asking for identifier."(requestUUID);
		if (!socket.waitForData(timeout)) {
			JSONValue timeoutJs = [
				"result": "Timeout"
			];
			log.infoF!"[>> %s] Timeout!"(requestUUID);
			socket.send(timeoutJs.toString(JSONOptions.doNotEscapeSlashes));
			return;
		}

		string identifier;
		try {
			auto res = parseJSON(socket.receiveText());
			ubyte[] requestedIdentifier = Base64.decode(res["identifier"].str());
			log.infoF!"[>> %s] Got it."(requestUUID);

			identifier = UUID(requestedIdentifier[0..16]).toString();
		} catch (Exception ex) {
			JSONValue response = [
				"result": "InvalidIdentifier"
			];

			log.infoF!"[>> %s] It is invalid: %s"(requestUUID, ex);
			socket.send(response.toString(JSONOptions.doNotEscapeSlashes));
			return;
		}

		log.infoF!("[<< %s] Correct identifier (%s).")(requestUUID, identifier);

		GC.disable(); // garbage collector can deallocate ADI parts since it can't find the pointers.
		scope(exit) {
			GC.enable();
			GC.collect();
		}
		scope ADI adi = makeGarbageCollectedADI(libraryPath);
		auto tmpProvisioningPath = provisioningPath.buildPath(identifier);
		file.mkdirRecurse(tmpProvisioningPath);
		adi.provisioningPath = tmpProvisioningPath;
		scope(exit) {
			if (file.exists(tmpProvisioningPath)) {
				file.rmdirRecurse(tmpProvisioningPath);
			}
		}
		adi.identifier = identifier.toUpper()[0..16];

		JSONValue response = [
			"result": "GiveStartProvisioningData"
		];
		log.infoF!"[>> %s] Okay asking for spim now."(requestUUID);

		socket.send(response.toString(JSONOptions.doNotEscapeSlashes));

		if (!socket.waitForData(timeout)) {
			JSONValue timeoutJs = [
				"result": "Timeout"
			];
			log.infoF!"[>> %s] Timeout!"(requestUUID);
			socket.send(timeoutJs.toString(JSONOptions.doNotEscapeSlashes));
			return;
		}

		uint session;
		try {
			auto res = parseJSON(socket.receiveText());

			string spim = res["spim"].str();
			log.infoF!"[<< %s] Received SPIM."(requestUUID);
			auto cpimAndCo = adi.startProvisioning(-2, Base64.decode(spim));
			session = cpimAndCo.session;
			scope(failure) adi.destroyProvisioning(session);

			response = [
				"result": "GiveEndProvisioningData",
				"cpim": Base64.encode(cpimAndCo.clientProvisioningIntermediateMetadata)
			];
			log.infoF!"[>> %s] Okay gimme ptm tk."(requestUUID);

			socket.send(response.toString(JSONOptions.doNotEscapeSlashes));
		} catch (Exception ex) {
			JSONValue error = [
				"result": "StartProvisioningError",
				"message": format!"%s (request id: %s)"(ex.msg, requestUUID)
			];
			log.errorF!"[>> %s] anisette-v3 error: %s"(requestUUID, ex);
			socket.send(error.toString());
			return;
		}


		if (!socket.waitForData(timeout)) {
			JSONValue timeoutJs = [
				"result": "Timeout"
			];
			log.infoF!"[>> %s] Timeout!"(requestUUID);
			socket.send(timeoutJs.toString(JSONOptions.doNotEscapeSlashes));
			return;
		}

		try {
			auto res = parseJSON(socket.receiveText());
			string ptm = res["ptm"].str();
			string tk = res["tk"].str();
			log.infoF!"[<< %s] Received PTM and TK."(requestUUID);

			adi.endProvisioning(session, Base64.decode(ptm), Base64.decode(tk));

			auto adiPath = adi.provisioningPath().buildPath("adi.pb");
			file.setAttributes(adiPath, 384); // 0600 = rw for owner

			response = [
				"result": "ProvisioningSuccess",
				"adi_pb": Base64.encode(
					cast(ubyte[]) file.read(adiPath)
				)
			];
		} catch (Exception ex) {
			JSONValue error = [
				"result": "EndProvisioningError",
				"message": format!"%s (request id: %s)"(ex.msg, requestUUID)
			];
			log.errorF!"[>> %s] anisette-v3 error: %s"(requestUUID, ex);
			socket.send(error.toString());
			return;
		}

		log.infoF!"[>> %s] Okay all right here is your provisioning data."(requestUUID);
		socket.send(response.toString(JSONOptions.doNotEscapeSlashes));
	}
}

enum appleRootCAPath = "/opt/apple-root-ca.pem";
__gshared string gsaUserAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0";

struct ClientProfile { string name; string clientInfo; string userAgent; }
immutable ClientProfile[] clientProfiles = [
	ClientProfile("macos-10.12.6", "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"),
	ClientProfile("macos-13.1", "<MacBookPro13,2> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", "akd/1.0 CFNetwork/808.1.4"),
	ClientProfile("windows-icloud", "<PC> <Windows;6.2(0,0);9200> <com.apple.AuthKit.Win/1.0 (com.apple.iCloud/7.21)>", "iCloud/7.21 (Windows; 6.2.9200; x86_64)"),
	ClientProfile("android-music", "<Android SDK built for x86_64> <Android;12;SE1A.211212.001.B1> <com.apple.AuthKit/1 (com.apple.android.music/5.1.0)>", "akd/1.0 CFNetwork/808.1.4"),
];
enum gsaStartUrl = "https://gsa.apple.com/grandslam/MidService/startMachineProvisioning";
enum gsaFinishUrl = "https://gsa.apple.com/grandslam/MidService/finalizeMachineProvisioning";
__gshared string v1RoutingInfo = "33883392";

/// Returns the text of the first `<key>key</key><string|integer|data>VALUE</...>` pair, or null.
string plistValue(const(char)[] body_, string key) {
	import std.regex;
	auto m = matchFirst(body_, regex(`<key>` ~ key ~ `</key>\s*<(?:string|integer|data)>([^<]*)</`));
	return m.empty ? null : m[1].idup;
}

/// POSTs a GrandSlam plist request (Header + Request dict) and returns the response body.
const(char)[] gsaPost(string url, const(char)[] requestInner, string ci = null, string userAgent = null) {
	if (ci is null) ci = clientInfo;
	if (userAgent is null) userAgent = gsaUserAgent;
	import std.datetime.systime : Clock;
	import std.datetime.timezone : UTC;
	import std.exception : enforce;
	auto log = getLogger();

	auto now = Clock.currTime(UTC());
	now.fracSecs = Duration.zero;

	const(char)[] body_ = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>Header</key>
<dict/>
<key>Request</key>
<dict>` ~ requestInner ~ `</dict>
</dict>
</plist>
`;

	auto http = HTTP(url);
	http.caInfo = appleRootCAPath;
	http.method = HTTP.Method.post;
	http.setUserAgent(userAgent);
	http.addRequestHeader("Accept", "*/*");
	http.addRequestHeader("X-Mme-Client-Info", ci);
	http.addRequestHeader("X-Mme-Device-Id", v1Device.uniqueDeviceIdentifier);
	http.addRequestHeader("X-Apple-I-MD-LU", v1Device.localUserUUID);
	http.addRequestHeader("X-Apple-I-Client-Time", now.toISOExtString());
	http.addRequestHeader("X-Apple-I-TimeZone", "GMT");
	http.addRequestHeader("X-Apple-Locale", "en_US");
	http.addRequestHeader("X-Apple-I-SRL-NO", "0");
	if (requestInner is null) {
		http.method = HTTP.Method.get;
	} else {
		http.setPostData(body_, "text/x-xml-plist");
	}

	char[] content;
	string respHeaders;
	http.onReceiveHeader = (in char[] key, in char[] value) { respHeaders ~= format!"%s: %s; "(key, value); };
	http.onReceive = (ubyte[] data) { content ~= cast(char[]) data; return data.length; };
	http.perform();

	auto code = http.statusLine.code;
	log.infoF!"GrandSlam %s -> HTTP %d, %d bytes, headers: %s body: %s"(url, code, content.length, respHeaders, content.replace("\n", " ").replace("\t", ""));
	if (code != 200) {
		log.errorF!"GrandSlam %s answered HTTP %d: %s"(url, code, content);
	}
	enforce(code == 200, format!"GrandSlam answered HTTP %d (ec %s: %s)"(code, plistValue(content, "ec"), plistValue(content, "em")));
	return content;
}

/// Provisions the anisette-v1 machine directly against GrandSlam.
/// Unlike Provision's ProvisioningSession, this tolerates Apple no longer
/// sending X-Apple-I-MD-RINFO in the finalize response.
void provisionV1Machine() {
	import std.exception : enforce;
	auto log = getLogger();
	string[] errors;
	foreach (profile; clientProfiles) {
		try {
			provisionV1MachineWith(profile.clientInfo, profile.userAgent);
			clientInfo = profile.clientInfo;
			gsaUserAgent = profile.userAgent;
			v1Device.serverFriendlyDescription = profile.clientInfo;
			log.infoF!"Client profile %s accepted by GrandSlam."(profile.name);
			return;
		} catch (Exception e) {
			log.errorF!"Client profile %s rejected: %s"(profile.name, e.msg);
			errors ~= profile.name ~ ": " ~ e.msg;
		}
	}
	enforce(false, format!"All client profiles rejected: %s"(errors));
}

void provisionV1MachineWith(string ci, string ua) {
	import std.exception : enforce;
	auto log = getLogger();

	string startUrl = gsaStartUrl, finishUrl = gsaFinishUrl;
	try {
		auto bag = gsaPost("https://gsa.apple.com/grandslam/GsService2/lookup", null, ci, ua);
		if (auto u = plistValue(bag, "midStartProvisioning")) startUrl = u;
		if (auto u = plistValue(bag, "midFinishProvisioning")) finishUrl = u;
	} catch (Exception e) {
		log.errorF!"lookup failed, using default URLs: %s"(e.msg);
	}
	log.infoF!"Provisioning URLs: %s %s"(startUrl, finishUrl);

	auto startBody = gsaPost(startUrl, "", ci, ua);
	string spim = plistValue(startBody, "spim");
	if (spim is null) log.errorF!"startMachineProvisioning response without spim: %s"(startBody);
	enforce(spim !is null, "GrandSlam did not return spim");

	string ptxid = plistValue(startBody, "ptxid");
	auto cpimAndCo = v1Adi.startProvisioning(dsId, Base64.decode(spim));
	scope(failure) v1Adi.destroyProvisioning(cpimAndCo.session);

	auto finishBody = gsaPost(finishUrl,
		"<key>cpim</key><string>" ~ Base64.encode(cpimAndCo.clientProvisioningIntermediateMetadata) ~ "</string>"
		~ (ptxid is null ? "" : "<key>ptxid</key><string>" ~ ptxid ~ "</string>"), ci, ua);
	string ptm = plistValue(finishBody, "ptm");
	string tk = plistValue(finishBody, "tk");
	if (ptm is null || tk is null) log.errorF!"finalizeMachineProvisioning response without ptm/tk: %s"(finishBody);
	enforce(ptm !is null && tk !is null, "GrandSlam did not return ptm/tk");

	v1Adi.endProvisioning(cpimAndCo.session, Base64.decode(ptm), Base64.decode(tk));

	string rinfo = plistValue(finishBody, "X-Apple-I-MD-RINFO");
	if (rinfo !is null && rinfo.length) v1RoutingInfo = rinfo;
	log.infoF!"Provisioning done! (RINFO %s, from Apple: %s)"(v1RoutingInfo, rinfo !is null);
}

private ADI makeGarbageCollectedADI(string libraryPath) {
	extern(C) void* malloc_GC(size_t sz) {
		return GC.malloc(sz, GC.BlkAttr.NO_MOVE | GC.BlkAttr.NO_SCAN);
	}

	extern(C) void free_GC(void* ptr) {
		GC.free(ptr);
	}

	AndroidLibrary storeServicesCore = new AndroidLibrary(libraryPath.buildPath("libstoreservicescore.so"), [
		"malloc": cast(void*) &malloc_GC,
		"free": cast(void*) &free_GC
	]);

	return new ADI(libraryPath, storeServicesCore);
}
