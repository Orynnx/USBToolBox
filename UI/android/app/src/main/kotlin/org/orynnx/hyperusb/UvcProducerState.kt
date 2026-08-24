package org.orynnx.hyperusb

/** Native producer lifecycle exposed to Dart through the UVC EventChannel. */
enum class UvcProducerState {
    STOPPED,
    CONNECTING_CORE,
    STARTING_SOURCE,
    SOURCE_READY,
    PRODUCER_CONNECTED,
    FORMAT_NEGOTIATED,
    HOST_STREAMING,
    FAILED;

    fun wireName(): String = name.lowercase()
}
