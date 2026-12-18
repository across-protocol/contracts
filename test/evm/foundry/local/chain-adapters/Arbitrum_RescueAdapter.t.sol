// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import { HubPoolTestBase } from "../../utils/HubPoolTestBase.sol";

import { Arbitrum_RescueAdapter } from "../../../../../contracts/chain-adapters/Arbitrum_RescueAdapter.sol";
import { ArbitrumInboxLike } from "../../../../../contracts/interfaces/ArbitrumBridge.sol";

/**
 * @title Arbitrum_RescueAdapterTest
 * @notice Tests that the HubPool owner can rescue ETH held by the HubPool's L2 alias via HubPool delegatecall.
 */
contract Arbitrum_RescueAdapterTest is HubPoolTestBase {
    uint256 constant RESCUE_CHAIN_ID = 999999;

    Arbitrum_RescueAdapter adapter;
    address inbox;
    address refundAddress;

    function setUp() public {
        createHubPoolFixture();

        inbox = makeAddr("inbox");
        refundAddress = makeAddr("refundAddress");
        vm.etch(inbox, hex"00");
        vm.mockCall(
            inbox,
            abi.encodeWithSelector(ArbitrumInboxLike.unsafeCreateRetryableTicket.selector),
            abi.encode(0)
        );

        adapter = new Arbitrum_RescueAdapter(ArbitrumInboxLike(inbox), refundAddress);
        fixture.hubPool.setCrossChainContracts(RESCUE_CHAIN_ID, address(adapter), makeAddr("unusedSpoke"));
    }

    function test_constructor_SetsRefundAddress() public view {
        assertEq(adapter.l2RefundL2Address(), refundAddress);
        assertEq(address(adapter.l1Inbox()), inbox);
    }

    function test_relayMessage_SendsRescueAmountToRefundAddress() public {
        uint256 rescueAmount = 13.9 ether;
        vm.deal(address(fixture.hubPool), adapter.getL1CallValue());

        vm.expectCall(
            inbox,
            adapter.getL1CallValue(),
            abi.encodeCall(
                ArbitrumInboxLike.unsafeCreateRetryableTicket,
                (
                    refundAddress,
                    rescueAmount,
                    adapter.l2MaxSubmissionCost(),
                    refundAddress,
                    refundAddress,
                    adapter.l2GasLimit(),
                    adapter.l2GasPrice(),
                    ""
                )
            )
        );
        fixture.hubPool.relaySpokePoolAdminFunction(RESCUE_CHAIN_ID, abi.encode(rescueAmount));

        assertEq(address(fixture.hubPool).balance, 0);
    }

    function test_relayMessage_RevertsWithoutEthForL1CallValue() public {
        vm.deal(address(fixture.hubPool), adapter.getL1CallValue() - 1);

        vm.expectRevert();
        fixture.hubPool.relaySpokePoolAdminFunction(RESCUE_CHAIN_ID, abi.encode(1 ether));
    }
}
