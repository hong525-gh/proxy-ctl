// Browser WebRTC hardening — install with 10_design/browser-webrtc/README.md.
//
// Firefox re-applies user.js at every start, so the value survives about:config
// edits and profile preference churn. It only takes effect after a restart.
//
// media.peerconnection.ice.proxy_only: ICE candidates must go through the
// configured proxy; without it, STUN/UDP leaves the machine directly and any
// page can learn the real public IP (see README.md for the measurement).
user_pref("media.peerconnection.ice.proxy_only", true);
