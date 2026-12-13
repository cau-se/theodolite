package rocks.theodolite.kubernetes.slo

import com.fasterxml.jackson.databind.ObjectMapper
import com.fasterxml.jackson.databind.exc.UnrecognizedPropertyException
import org.junit.jupiter.api.Test

import org.junit.jupiter.api.Assertions.*

class PrometheusResponseTest {

    private val objectMapper = ObjectMapper()

    @Test
    fun testSingleTimeseriesListConvert() {
        val prometheusResponse = readSingleTimeseriesResponse()
        val resultsList = prometheusResponse.getResultAsList()
        assertEquals(126, resultsList.size)
    }

    @Test
    fun testSingleTimeseriesWithNoMillisListConvert() {
        val prometheusResponse = readSingleTimeseriesNoMillisResponse()
        val resultsList = prometheusResponse.getResultAsList()
        assertEquals(11, resultsList.size)
    }

    @Test
    fun testNoTimeseriesListConvert() {
        val prometheusResponse = readNoTimeseriesResponse()
        val resultsList = prometheusResponse.getResultAsList()
        assertEquals(0, resultsList.size)
    }

    @Test
    fun testMultiTimeseriesListConvertWithOnlyFirst() {
        val prometheusResponse = readMultiTimeseriesResponse()
        val resultsList = prometheusResponse.getResultAsList()
        assertEquals(17, resultsList.size)
    }

    @Test
    fun testMultiTimeseriesListConvertWithoutOnlyFirst() {
        val prometheusResponse = readMultiTimeseriesResponse()
        val resultsList = prometheusResponse.getResultAsList(onlyFirst = false)
        assertEquals(1700, resultsList.size)
    }

    @Test
    fun testResponseWithInfosAndWarnings() {
        val json = """
            {
              "status": "success",
              "data": {
                "resultType": "matrix",
                "result": [ { "metric": { "job": "test" }, "values": [ [ 1702453425.792, "1.0" ] ] } ]
              },
              "warnings": [ "some warning" ],
              "infos": [ "PromQL info: metric might not be a counter, name does not end in _total/_sum/_count/_bucket: \"up\" (1:6)" ]
            }
        """.trimIndent()
        val prometheusResponse = PrometheusResponse.fromString(json)
        assertEquals(listOf("some warning"), prometheusResponse.warnings)
        assertEquals(1, prometheusResponse.infos?.size)
        assertTrue(prometheusResponse.infos!![0].startsWith("PromQL info: metric might not be a counter"))
        assertEquals(1, prometheusResponse.getResultAsList().size)
    }

    @Test
    fun testResponseWithoutInfosAndWarnings() {
        val json = """{ "status": "success", "data": { "resultType": "matrix", "result": [] } }"""
        val prometheusResponse = PrometheusResponse.fromString(json)
        assertNull(prometheusResponse.warnings)
        assertNull(prometheusResponse.infos)
    }

    @Test
    fun testResponseWithUnknownFieldIsRejected() {
        val json = """{ "status": "success", "data": { "resultType": "matrix", "result": [] }, "unknown": "value" }"""
        assertThrows(UnrecognizedPropertyException::class.java) {
            PrometheusResponse.fromString(json)
        }
    }

    private fun readMultiTimeseriesResponse(): PrometheusResponse {
        return objectMapper.readValue(
                javaClass.getResourceAsStream("/prometheus-response/multi-timeseries.json"),
                PrometheusResponse::class.java
        )
    }

    private fun readSingleTimeseriesResponse(): PrometheusResponse {
        return objectMapper.readValue(
                javaClass.getResourceAsStream("/prometheus-response/single-timeseries.json"),
                PrometheusResponse::class.java
        )
    }

    private fun readSingleTimeseriesNoMillisResponse(): PrometheusResponse {
        return objectMapper.readValue(
                javaClass.getResourceAsStream("/prometheus-response/single-timeseries-nomillis.json"),
                PrometheusResponse::class.java
        )
    }

    private fun readNoTimeseriesResponse(): PrometheusResponse {
        return objectMapper.readValue(
                javaClass.getResourceAsStream("/prometheus-response/empty-timeseries.json"),
                PrometheusResponse::class.java
        )
    }

}