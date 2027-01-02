package com.devsecops;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.springframework.http.HttpMethod;
import org.springframework.http.MediaType;
import org.springframework.test.web.client.MockRestServiceServer;
import org.springframework.web.client.HttpServerErrorException;

import static org.junit.Assert.assertEquals;
import static org.springframework.test.web.client.match.MockRestRequestMatchers.method;
import static org.springframework.test.web.client.match.MockRestRequestMatchers.requestTo;
import static org.springframework.test.web.client.response.MockRestResponseCreators.withServerError;
import static org.springframework.test.web.client.response.MockRestResponseCreators.withSuccess;

public class NumericControllerTests {

    private static final String NODE_SERVICE = "http://node-service:5000/plusone/";
    private NumericController.compare controller;
    private MockRestServiceServer server;

    @Before
    public void setUp() {
        NumericController outer = new NumericController();
        controller = outer.new compare();
        server = MockRestServiceServer.createServer(outer.restTemplate);
    }

    @After
    public void verifyRequests() {
        server.verify();
    }

    @Test
    public void welcomeReturnsExpectedMessage() {
        assertEquals("Kubernetes DevSecOps", controller.welcome());
    }

    @Test
    public void compareAtBoundaryFifty() {
        assertEquals("Smaller than or equal to 50",
                controller.compareToFifty(50));
    }

    @Test
    public void compareNegativeNumber() {
        assertEquals("Smaller than or equal to 50",
                controller.compareToFifty(-1));
    }

    @Test
    public void incrementPositiveNumber() {
        server.expect(requestTo(NODE_SERVICE + "49"))
                .andExpect(method(HttpMethod.GET))
                .andRespond(withSuccess("50", MediaType.TEXT_PLAIN));

        assertEquals(50, controller.increment(49));
    }

    @Test
    public void incrementNegativeNumber() {
        server.expect(requestTo(NODE_SERVICE + "-1"))
                .andExpect(method(HttpMethod.GET))
                .andRespond(withSuccess("0", MediaType.TEXT_PLAIN));

        assertEquals(0, controller.increment(-1));
    }

    @Test(expected = NumberFormatException.class)
    public void incrementRejectsNonNumericResponse() {
        server.expect(requestTo(NODE_SERVICE + "49"))
                .andExpect(method(HttpMethod.GET))
                .andRespond(withSuccess("not-a-number", MediaType.TEXT_PLAIN));

        controller.increment(49);
    }

    @Test(expected = HttpServerErrorException.class)
    public void incrementPropagatesUpstreamServerError() {
        server.expect(requestTo(NODE_SERVICE + "49"))
                .andExpect(method(HttpMethod.GET))
                .andRespond(withServerError());

        controller.increment(49);
    }
}
